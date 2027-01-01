// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import AppKit
import Foundation
import Observation
import os
import Photos
import SolstonePhotoKit
import SolstonePhotosCore

/// Keeps automatic Photos requests from starting while the whole Mac is paused. A scan waits, and then
/// carries on with the request it was about to make. Anything else is refused: the next check asks again.
@MainActor
final class MacPhotosPauseHold {
    enum Rule: Sendable { case wait, refuse }

    /// Whether the scan a request belongs to is still wanted. Set by the source; without one, a pause
    /// ends the scan.
    var isStillWanted: @MainActor () -> Bool = { false }
    private let ownerPaused: @MainActor () -> Bool
    private let pairedJournal: @MainActor () -> String?
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var endedCount = 0

    init(ownerPaused: @escaping @MainActor () -> Bool, pairedJournal: @escaping @MainActor () -> String?) {
        self.ownerPaused = ownerPaused
        self.pairedJournal = pairedJournal
    }

    var isHolding: Bool { !waiting.isEmpty }

    /// Returns what `resolve` finds, once the Mac isn't paused. The pause is read again after it, because
    /// finding the journal can take a while. Throws `CancellationError` if the request is refused, or if
    /// it met a pause and is no longer wanted or would reach another journal.
    func pass<Answer: Sendable>(_ rule: Rule, resolve: @Sendable () async throws -> Answer) async throws -> Answer {
        let ended = endedCount
        let journal = pairedJournal()
        var metPause = false
        while true {
            while ownerPaused() {
                metPause = true
                guard rule == .wait, isCurrent(ended, journal) else { throw CancellationError() }
                await withCheckedContinuation { waiting.append($0) }
            }
            let answer = try await resolve()
            if ownerPaused() { continue }
            if metPause, !isCurrent(ended, journal) { throw CancellationError() }
            return answer
        }
    }

    /// Lets waiting requests look again. Called on every nudge, so also when the owner resumes.
    func recheck() {
        let held = waiting
        waiting = []
        held.forEach { $0.resume() }
    }

    /// The engine has ended, or is about to end, the work that waiting requests belong to.
    func endWork() {
        endedCount += 1
        recheck()
    }

    private func isCurrent(_ ended: Int, _ journal: String?) -> Bool {
        endedCount == ended && pairedJournal() == journal && isStillWanted()
    }
}

/// HTTP transport for Mac Photo Library over the app's single shared `UploadClient`
/// (`AppState.folderSourceClient`, `uploadConnectionsPerHost = 2` — never a second `URLSession`).
/// Gates capability strictly on `photos_library_mac` so an older single-library journal is never
/// sent `scan/start`.
final class MacPhotosLibraryTransport: PhotosLibraryTransport, Sendable {
    private let journal: UploadClient
    private let serverURL: @Sendable () async -> String?
    private let admitSend: @Sendable () async -> Bool
    private let pauseHold: MacPhotosPauseHold?

    init(
        journal: UploadClient,
        serverURL: @escaping @Sendable () async -> String?,
        admitSend: @escaping @Sendable () async -> Bool,
        pauseHold: MacPhotosPauseHold?
    ) {
        self.journal = journal
        self.serverURL = serverURL
        self.admitSend = admitSend
        self.pauseHold = pauseHold
    }

    /// Where a request goes. `whilePaused` is nil for the owner's own choices and the device's status.
    private func address(whilePaused rule: MacPhotosPauseHold.Rule?) async throws -> String {
        let resolve: @Sendable () async throws -> String = { [admitSend, serverURL] in
            guard await admitSend() else {
                throw PhotosLibraryTransportError.sendNotAdmitted
            }
            guard let base = await serverURL() else {
                throw PhotosLibraryTransportError.unpaired
            }
            return base
        }
        guard let rule, let pauseHold else { return try await resolve() }
        return try await pauseHold.pass(rule, resolve: resolve)
    }

    func capabilities() async -> [String]? {
        guard let base = await serverURL() else { return nil }
        return try? await journal.journalCapabilities(serverURL: base)
    }

    func checkCapability() async -> Bool? {
        guard let caps = await capabilities() else { return nil }
        return caps.contains(PhotosLibraryWire.macCapability)
    }

    func postScanStart(_ payload: PhotosScanStartPayload) async throws {
        try await postJSON(path: "/app/devices/photos-library/scan/start", payload: payload, whilePaused: .wait)
    }

    func postScanBatch(_ payload: PhotosScanBatchPayload) async throws {
        try await postJSON(path: "/app/devices/photos-library/scan/batch", payload: payload, whilePaused: .wait)
    }

    func postScanFinish(_ payload: PhotosScanFinishPayload) async throws {
        try await postJSON(path: "/app/devices/photos-library/scan/finish", payload: payload, whilePaused: .wait)
    }

    func postScanChanges(_ payload: PhotosScanChangesPayload) async throws {
        let body = try JSONEncoder().encode(payload)
        let limit = PhotosLibraryWire.maxDeltaBytesForChanges
        if body.count > limit {
            throw PhotosLibraryTransportError.payloadTooLarge(bytes: body.count, limit: limit)
        }
        try await postEncodedJSON(path: "/app/devices/photos-library/scan/changes", body: body, whilePaused: .refuse)
    }

    func postStatus(_ payload: PhotosDeviceStatusPayload) async throws {
        try await postJSON(path: "/app/devices/photos-library/status", payload: payload)
    }

    func fetchWanted(limit: Int) async throws -> PhotosWantedResponse {
        let base = try await address(whilePaused: .refuse)
        let capped = max(1, min(limit, 100))
        let reply = try await journal.folderRawGet(
            serverURL: base,
            path: "/app/devices/photos-library/wanted?limit=\(capped)"
        )
        guard (200..<300).contains(reply.statusCode) else {
            throw PhotosLibraryTransportError.classifyHTTPFailure(statusCode: reply.statusCode, data: reply.data)
        }
        guard let decoded = try? JSONDecoder().decode(PhotosWantedResponse.self, from: reply.data) else {
            throw PhotosLibraryTransportError.decodeFailed
        }
        return decoded
    }

    func postCopy(_ payload: PhotosCopyUploadPayload) async throws -> PhotosCopyReceipt {
        let data: Data
        if let encodedJPEG = payload.jpegBase64, !encodedJPEG.isEmpty, let tracker = journal.transferActivity {
            let byteCount = Int64(encodedJPEG.utf8.count)
            data = try await tracker.withTransfer {
                let response = try await postJSON(path: "/app/devices/photos-library/copy", payload: payload, whilePaused: .refuse)
                tracker.recordTransferredBytes(byteCount)
                return response
            }
        } else {
            data = try await postJSON(path: "/app/devices/photos-library/copy", payload: payload, whilePaused: .refuse)
        }
        return try PhotosCopyReceipt.decode(data, submittedStatus: payload.status)
    }

    func fetchDashboardState() async -> PhotosJournalDashboardSummary? {
        guard case .ok(let summary) = await fetchDashboardStateResult() else { return nil }
        return summary
    }

    func fetchDashboardStateResult() async -> PhotosDashboardFetchResult {
        guard await admitSend(),
              let base = await serverURL()
        else { return .failed }
        guard let reply = try? await journal.folderRawGet(
            serverURL: base,
            path: "/app/sources/photos/api/state"
        ) else { return .failed }
        if reply.statusCode == 404 {
            return .notFound
        }
        guard (200..<300).contains(reply.statusCode),
              let decoded = try? JSONDecoder().decode(PhotosJournalDashboardSummary.self, from: reply.data)
        else { return .failed }
        return .ok(decoded)
    }

    func postPause() async throws {
        try await postJSON(path: "/app/sources/photos/api/pause", payload: [String: String]())
    }

    func postResume() async throws {
        try await postJSON(path: "/app/sources/photos/api/resume", payload: [String: String]())
    }

    func postTurnOff() async throws -> PhotosJournalDashboardSummary? {
        let data = try await postJSON(path: "/app/sources/photos/api/turn-off", payload: [String: String]())
        return try? JSONDecoder().decode(PhotosJournalDashboardSummary.self, from: data)
    }

    @discardableResult
    private func postJSON<T: Encodable>(
        path: String,
        payload: T,
        whilePaused rule: MacPhotosPauseHold.Rule? = nil
    ) async throws -> Data {
        let body = try JSONEncoder().encode(payload)
        return try await postEncodedJSON(path: path, body: body, whilePaused: rule)
    }

    @discardableResult
    private func postEncodedJSON(
        path: String,
        body: Data,
        whilePaused rule: MacPhotosPauseHold.Rule?
    ) async throws -> Data {
        let base = try await address(whilePaused: rule)
        let reply = try await journal.folderRawPostJSON(serverURL: base, path: path, body: body)
        guard (200..<300).contains(reply.statusCode) else {
            throw PhotosLibraryTransportError.classifyHTTPFailure(statusCode: reply.statusCode, data: reply.data)
        }
        return reply.data
    }
}

extension PhotosAccessState {
    /// Whether this Mac may touch PhotoKit beyond `PHPhotoLibrary.authorizationStatus(for:)`.
    /// While access is undecided, registering an observer or fetching makes PhotoKit show the
    /// Photos prompt and wait for the answer on the calling thread (2.0.92: the availability
    /// observer did this at launch, before the menu bar item appeared). The source holds library
    /// state reads back with them: until the owner turns the source on and answers the prompt
    /// `requestPhotosAccess()` raises, it does nothing in PhotoKit but read the status.
    var allowsPhotoKitContact: Bool { self == .full || self == .limited }
}

/// Wraps a `PhotosLibraryMediaAccess` (production `PhotoKitLibrary` or test fake) to enforce
/// macOS System Photo Library availability and switch safety:
/// - Persists `switch-guard.flag` (`armedAt=<epoch>`) across relaunches until a fresh full scan
///   succeeds after a System Photo Library switch (explicit `PHPhotosError` 3143 OR silent switch
///   detected via smart-album identity change when `photolibraryd` restarts without firing 3143).
/// - Persists `library-fingerprint.txt` (canonical `Recents` smart-album local identifier) when a
///   full scan completes so ordinary token expiry (`3105`) is NOT treated as a library switch.
/// - Treats ambiguous availability (e.g. cold launch with an unmounted external library where
///   `unavailabilityReason` is `nil`, the archived `PHPersistentChangeToken` decodes to `nil`,
///   and smart-album enumeration returns empty) as retryable unavailability: no `"gone"`, no
///   `removed_ids`, and no empty replacement scan until a readable library is positively proved.
/// - Preserves healthy empty libraries (`0` assets with a decodable `PHPersistentChangeToken` and
///   a non-empty smart-album catalog).
final class MacPhotosMediaAdapter: PhotosLibraryMediaAccess, Sendable {
    private static let armedAtPrefix = "armedAt="
    private static let recentsSmartAlbumSubtype = 209
    private let inner: any PhotosLibraryMediaAccess
    private let flagURL: URL
    private let fingerprintURL: URL
    private let tokenValidator: @Sendable (Data) -> Bool
    private let now: @Sendable () -> Date
    private let switchGuardArmedAtLock: OSAllocatedUnfairLock<Date?>
    private let libraryFingerprintLock: OSAllocatedUnfairLock<String?>
    private let pendingFingerprintLock: OSAllocatedUnfairLock<(fingerprint: String, recordedAt: Date)?>
    private let lastObservedScanLock: OSAllocatedUnfairLock<(completedAt: Date, startedAt: Date)?>
    private let inferredUnavailableLock: OSAllocatedUnfairLock<PhotosLibraryAvailabilityState?>
    private let awaitingRecoveryScanAtLock: OSAllocatedUnfairLock<Date?>
    private let completedFullScanReaderLock: OSAllocatedUnfairLock<(@Sendable () async -> Date?)?>

    init(
        inner: any PhotosLibraryMediaAccess,
        stateDirectory: URL,
        tokenValidator: @escaping @Sendable (Data) -> Bool = MacPhotosMediaAdapter.isReadableArchivedChangeToken,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.inner = inner
        self.flagURL = stateDirectory.appendingPathComponent("switch-guard.flag")
        self.fingerprintURL = stateDirectory.appendingPathComponent("library-fingerprint.txt")
        self.tokenValidator = tokenValidator
        self.now = now
        let persisted = Self.readPersistedArmedAt(from: flagURL)
        self.switchGuardArmedAtLock = OSAllocatedUnfairLock(initialState: persisted)
        self.libraryFingerprintLock = OSAllocatedUnfairLock(
            initialState: Self.readPersistedFingerprint(from: fingerprintURL)
        )
        self.pendingFingerprintLock = OSAllocatedUnfairLock(initialState: nil)
        self.lastObservedScanLock = OSAllocatedUnfairLock(initialState: nil)
        self.inferredUnavailableLock = OSAllocatedUnfairLock(initialState: nil)
        self.awaitingRecoveryScanAtLock = OSAllocatedUnfairLock(initialState: nil)
        self.completedFullScanReaderLock = OSAllocatedUnfairLock(initialState: nil)
    }

    func setCompletedFullScanReader(_ reader: (@Sendable () async -> Date?)?) {
        completedFullScanReaderLock.withLock { $0 = reader }
    }

    /// Validates an archived `PHPersistentChangeToken` via `NSKeyedUnarchiver` rather than raw
    /// byte length, catching Objective-C `nil` tokens archived as `$null` when PhotoKit opens an
    /// offline library bundle.
    static func isReadableArchivedChangeToken(_ data: Data) -> Bool {
        guard !data.isEmpty else { return false }
        return (try? NSKeyedUnarchiver.unarchivedObject(
            ofClass: PHPersistentChangeToken.self,
            from: data
        )) != nil
    }

    /// Extracts a stable per-library identity from public smart-album identifiers (preferring the
    /// system `Recents` smart album, subtype 209).
    static func canonicalLibraryFingerprint(from catalog: [PhotosSmartAlbumEntry]) -> String? {
        if let recents = catalog.first(where: { $0.subtype == recentsSmartAlbumSubtype }) {
            let trimmed = recents.id.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return catalog
            .sorted { $0.subtype < $1.subtype }
            .lazy
            .map { $0.id.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    var isSwitchGuardActive: Bool {
        switchGuardArmedAtLock.withLock { $0 != nil }
    }

    var switchGuardArmedAt: Date? {
        switchGuardArmedAtLock.withLock { $0 }
    }

    var isAwaitingRecoveryScan: Bool {
        awaitingRecoveryScanAtLock.withLock { $0 != nil }
    }

    var persistedLibraryFingerprint: String? {
        libraryFingerprintLock.withLock { $0 }
    }

    func armLibrarySwitchGuard(at date: Date? = nil) {
        let timestamp = date ?? now()
        switchGuardArmedAtLock.withLock { $0 = timestamp }
        try? FileManager.default.createDirectory(
            at: flagURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let body = "\(Self.armedAtPrefix)\(timestamp.timeIntervalSince1970)"
        try? Data(body.utf8).write(to: flagURL, options: .atomic)
    }

    func clearLibrarySwitchGuard() {
        clearSwitchGuardFlagOnly()
        awaitingRecoveryScanAtLock.withLock { $0 = nil }
    }

    private func clearSwitchGuardFlagOnly() {
        switchGuardArmedAtLock.withLock { $0 = nil }
        try? FileManager.default.removeItem(at: flagURL)
    }

    func resetPersistedIdentity() {
        clearLibrarySwitchGuard()
        libraryFingerprintLock.withLock { $0 = nil }
        pendingFingerprintLock.withLock { $0 = nil }
        lastObservedScanLock.withLock { $0 = nil }
        inferredUnavailableLock.withLock { $0 = nil }
        try? FileManager.default.removeItem(at: fingerprintURL)
    }

    func commitCompletedFullScan(lastFullScanAt: Date?) {
        reconcileCompletedFullScan(lastFullScanAt: lastFullScanAt)
    }

    func reconcileCompletedFullScan(lastFullScanAt: Date?) {
        guard let lastFullScanAt else { return }
        let armedAt = switchGuardArmedAt
        var committedScanStartedAt: Date?
        if let pending = pendingFingerprintLock.withLock({ val -> (fingerprint: String, recordedAt: Date)? in
            guard let item = val, lastFullScanAt >= item.recordedAt else { return nil }
            val = nil
            return item
        }) {
            lastObservedScanLock.withLock { $0 = (lastFullScanAt, pending.recordedAt) }
            committedScanStartedAt = pending.recordedAt
            if armedAt == nil || pending.recordedAt >= armedAt! {
                persistLibraryFingerprint(pending.fingerprint)
            }
        } else if let prior = lastObservedScanLock.withLock({ $0 }), prior.completedAt == lastFullScanAt {
            committedScanStartedAt = prior.startedAt
        }
        let effectiveAt = committedScanStartedAt ?? lastFullScanAt
        awaitingRecoveryScanAtLock.withLock { setAt in
            if let existing = setAt, effectiveAt >= existing {
                setAt = nil
            }
        }
        if let armedAt, effectiveAt >= armedAt {
            clearSwitchGuardFlagOnly()
        }
    }

    private func reconcileCompletedFullScanIfNeeded() async {
        let needsCheck = pendingFingerprintLock.withLock { $0 != nil }
            || isSwitchGuardActive
            || isAwaitingRecoveryScan
        guard needsCheck,
              let reader = completedFullScanReaderLock.withLock({ $0 })
        else { return }
        let completedAt = await reader()
        reconcileCompletedFullScan(lastFullScanAt: completedAt)
    }

    private func persistLibraryFingerprint(_ fingerprint: String) {
        libraryFingerprintLock.withLock { $0 = fingerprint }
        try? FileManager.default.createDirectory(
            at: fingerprintURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? Data(fingerprint.utf8).write(to: fingerprintURL, options: .atomic)
    }

    private static func readPersistedFingerprint(from url: URL) -> String? {
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func readPersistedArmedAt(from url: URL) -> Date? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        if let raw = try? String(contentsOf: url, encoding: .utf8) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix(armedAtPrefix),
               let secs = Double(trimmed.dropFirst(armedAtPrefix.count)),
               secs.isFinite {
                return Date(timeIntervalSince1970: secs)
            }
        }
        if let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey]),
           let mtime = vals.contentModificationDate {
            return mtime
        }
        return Date()
    }

    private func markAmbiguousUnavailable() -> PhotosLibraryAvailabilityState {
        let raw = inner.libraryAvailability()
        if raw != .available {
            inferredUnavailableLock.withLock { $0 = nil }
            return raw
        }
        let inferred = PhotosLibraryAvailabilityState.unavailable(code: -1)
        inferredUnavailableLock.withLock { $0 = inferred }
        return inferred
    }

    private func clearInferredUnavailable() {
        inferredUnavailableLock.withLock { $0 = nil }
    }

    private func probeReadableLibrary() async -> (readable: Bool, catalog: [PhotosSmartAlbumEntry]) {
        guard inner.photosAccess() == .full, inner.libraryAvailability() == .available else {
            return (false, [])
        }
        guard let token = await inner.currentPhotosChangeToken(), tokenValidator(token) else {
            return (false, [])
        }
        guard let catalog = try? await inner.fetchSmartAlbumCatalog(), !catalog.isEmpty else {
            return (false, [])
        }
        guard inner.libraryAvailability() == .available else {
            return (false, [])
        }
        return (true, catalog)
    }

    private func detectSilentSwitchIfChanged(catalog: [PhotosSmartAlbumEntry]) -> Bool {
        guard let saved = persistedLibraryFingerprint,
              let live = Self.canonicalLibraryFingerprint(from: catalog),
              saved != live
        else { return false }
        if !isSwitchGuardActive {
            armLibrarySwitchGuard(at: now())
        }
        return true
    }

    /// Re-evaluates library readability off the main actor. Clears inferred cold-unmount state as
    /// soon as a remounted/relaunched library is proved readable, and arms the persisted switch
    /// guard if the System Photo Library identity changed without delivering `PHPhotosError` 3143.
    func refreshAvailability() async -> PhotosLibraryAvailabilityState {
        guard inner.photosAccess().allowsPhotoKitContact else {
            clearInferredUnavailable()
            return .available
        }
        let raw = inner.libraryAvailability()
        if raw != .available {
            clearInferredUnavailable()
            return raw
        }
        guard inner.photosAccess() == .full else {
            clearInferredUnavailable()
            return .available
        }
        await reconcileCompletedFullScanIfNeeded()
        let probe = await probeReadableLibrary()
        guard probe.readable else {
            return markAmbiguousUnavailable()
        }
        clearInferredUnavailable()
        _ = detectSilentSwitchIfChanged(catalog: probe.catalog)
        return .available
    }

    func photosAccess() -> PhotosAccessState { inner.photosAccess() }
    func requestPhotosAccess() async -> PhotosAccessState { await inner.requestPhotosAccess() }
    func setPhotosLibraryObserving(_ on: Bool) { inner.setPhotosLibraryObserving(on) }
    func addPhotosLibraryOnChange(_ listener: @escaping @Sendable () -> Void) { inner.addPhotosLibraryOnChange(listener) }

    /// Reads no library state until the owner has granted access: before that, only
    /// `authorizationStatus` is safe (see `allowsPhotoKitContact`).
    func libraryAvailability() -> PhotosLibraryAvailabilityState {
        guard inner.photosAccess().allowsPhotoKitContact else { return .available }
        let raw = inner.libraryAvailability()
        if raw != .available {
            return raw
        }
        return inferredUnavailableLock.withLock { $0 } ?? .available
    }

    func addPhotosLibraryAvailabilityOnChange(_ listener: @escaping @Sendable (PhotosLibraryAvailabilityState) -> Void) {
        inner.addPhotosLibraryAvailabilityOnChange { [weak self] next in
            if next == .available {
                self?.clearInferredUnavailable()
            } else {
                self?.inferredUnavailableLock.withLock { $0 = nil }
            }
            listener(next)
        }
    }

    func fetchSmartAlbumCatalog() async throws -> [PhotosSmartAlbumEntry] {
        let raw = inner.libraryAvailability()
        guard raw == .available else {
            throw PhotosLibraryPhotoKitError.libraryUnavailable(raw)
        }
        let catalog = try await inner.fetchSmartAlbumCatalog()
        guard !catalog.isEmpty,
              let token = await inner.currentPhotosChangeToken(),
              tokenValidator(token),
              inner.libraryAvailability() == .available
        else {
            throw PhotosLibraryPhotoKitError.libraryUnavailable(markAmbiguousUnavailable())
        }
        clearInferredUnavailable()
        return catalog
    }

    func scanAllVisibleMetadata(
        batchSize: Int,
        onBatch: @escaping @Sendable (Int, [PhotosScanAssetRow], Int) async throws -> Void
    ) async throws -> PhotosFullScanSummary {
        let probe = await probeReadableLibrary()
        guard probe.readable else {
            throw PhotosLibraryPhotoKitError.libraryUnavailable(markAmbiguousUnavailable())
        }
        clearInferredUnavailable()
        let scanStartedAt = now()
        let preFingerprint = Self.canonicalLibraryFingerprint(from: probe.catalog)
        let summary = try await inner.scanAllVisibleMetadata(batchSize: batchSize, onBatch: onBatch)
        guard inner.libraryAvailability() == .available,
              let scanToken = summary.changeToken,
              tokenValidator(scanToken)
        else {
            throw PhotosLibraryPhotoKitError.libraryUnavailable(markAmbiguousUnavailable())
        }
        // Extra guard against a library detaching or silently switching right as the scan finishes:
        // confirm smart-album metadata is still readable and carries the same canonical fingerprint.
        let postProbe = await probeReadableLibrary()
        guard postProbe.readable else {
            throw PhotosLibraryPhotoKitError.libraryUnavailable(markAmbiguousUnavailable())
        }
        let postFingerprint = Self.canonicalLibraryFingerprint(from: postProbe.catalog)
        if let preFingerprint, let postFingerprint, preFingerprint != postFingerprint {
            armLibrarySwitchGuard(at: now())
            throw PhotosLibraryPhotoKitError.libraryUnavailable(.switchingSystemLibrary)
        }
        if let scannedFingerprint = postFingerprint ?? preFingerprint {
            pendingFingerprintLock.withLock { $0 = (scannedFingerprint, scanStartedAt) }
        }
        return summary
    }

    func fetchMetadataChanges(since token: Data?) async -> PhotosMetadataChanges {
        await reconcileCompletedFullScanIfNeeded()
        let probe = await probeReadableLibrary()
        guard probe.readable else {
            _ = markAmbiguousUnavailable()
            return .failed(domain: "NSCocoaErrorDomain", code: -1, summary: "photo library unavailable")
        }
        clearInferredUnavailable()
        if detectSilentSwitchIfChanged(catalog: probe.catalog) || isSwitchGuardActive {
            return .expired(reason: "library_switched")
        }
        let preFingerprint = Self.canonicalLibraryFingerprint(from: probe.catalog)
        let result = await inner.fetchMetadataChanges(since: token)
        switch result {
        case .delta(_, let removedIDs, let nextToken, _):
            if inner.libraryAvailability() != .available {
                return .failed(domain: "NSCocoaErrorDomain", code: -1, summary: "photo library unavailable")
            }
            if let nextToken, !tokenValidator(nextToken) {
                _ = markAmbiguousUnavailable()
                return .failed(domain: "NSCocoaErrorDomain", code: -1, summary: "unreadable photo library change token")
            }
            var verifiedFingerprint = preFingerprint
            if !removedIDs.isEmpty {
                let postProbe = await probeReadableLibrary()
                guard postProbe.readable else {
                    _ = markAmbiguousUnavailable()
                    return .failed(domain: "NSCocoaErrorDomain", code: -1, summary: "photo library unavailable")
                }
                if detectSilentSwitchIfChanged(catalog: postProbe.catalog) {
                    return .expired(reason: "library_switched")
                }
                let postFingerprint = Self.canonicalLibraryFingerprint(from: postProbe.catalog)
                if let preFingerprint, let postFingerprint, preFingerprint != postFingerprint {
                    armLibrarySwitchGuard(at: now())
                    return .expired(reason: "library_switched")
                }
                verifiedFingerprint = postFingerprint ?? preFingerprint
            }
            // Legacy upgrade path: once a completed pre-fingerprint state verifies its saved
            // change token via a real `.delta` response, seed `library-fingerprint.txt` so future
            // silent switches are caught and genuine removals can report normally.
            if persistedLibraryFingerprint == nil,
               !isSwitchGuardActive,
               !isAwaitingRecoveryScan,
               let token,
               tokenValidator(token),
               let verifiedFingerprint {
                persistLibraryFingerprint(verifiedFingerprint)
            }
            return result
        case .expired(let reason):
            let postProbe = await probeReadableLibrary()
            guard postProbe.readable else {
                _ = markAmbiguousUnavailable()
                return .failed(domain: "NSCocoaErrorDomain", code: -1, summary: "photo library unavailable")
            }
            if detectSilentSwitchIfChanged(catalog: postProbe.catalog) {
                return .expired(reason: "library_switched")
            }
            // Ordinary token expiry (e.g. 3105) on the same library identity (or an unseeded
            // legacy token rejected by a different library): do NOT persist switch-guard.flag as a
            // library switch, only suppress false "gone" reports in memory until a fresh recovery
            // full scan completes (checked by timestamp, never cleared on an older prior scan).
            let expiredAt = now()
            awaitingRecoveryScanAtLock.withLock { $0 = expiredAt }
            return .expired(reason: reason)
        case .failed:
            let postProbe = await probeReadableLibrary()
            if !postProbe.readable {
                _ = markAmbiguousUnavailable()
            }
            return result
        case .tooLarge:
            let tooLargeAt = now()
            awaitingRecoveryScanAtLock.withLock { $0 = tooLargeAt }
            return result
        case .cancelled:
            return result
        }
    }

    func currentPhotosChangeToken() async -> Data? {
        guard inner.libraryAvailability() == .available,
              let data = await inner.currentPhotosChangeToken(),
              tokenValidator(data)
        else { return nil }
        return data
    }

    func exportPhotoCopy(
        localIdentifier: String,
        cloudID: String?,
        maxEdge: Int,
        allowNetwork: Bool
    ) async -> PhotosCopyExportResult {
        guard libraryAvailability() == .available else {
            return .failed
        }
        let result = await inner.exportPhotoCopy(
            localIdentifier: localIdentifier,
            cloudID: cloudID,
            maxEdge: maxEdge,
            allowNetwork: allowNetwork
        )
        if result == .missingOnDevice {
            await reconcileCompletedFullScanIfNeeded()
            // Never report photos "gone" across a switch, pending recovery scan, unverified
            // pre-fingerprint baseline (e.g. upgrade from a pre-fingerprint state), or unreadable
            // library.
            if isSwitchGuardActive || isAwaitingRecoveryScan || persistedLibraryFingerprint == nil {
                return .failed
            }
            let probe = await probeReadableLibrary()
            guard probe.readable else {
                _ = markAmbiguousUnavailable()
                return .failed
            }
            if detectSilentSwitchIfChanged(catalog: probe.catalog) {
                return .failed
            }
        }
        return result
    }

    func originalUnmodifiedBytesSHA256(localIdentifier: String, cloudID: String?) async -> String? {
        guard libraryAvailability() == .available else { return nil }
        return await inner.originalUnmodifiedBytesSHA256(localIdentifier: localIdentifier, cloudID: cloudID)
    }
}

/// Durable on-disk Protocol v3 outbox for Mac Photo Library preview JPEGs.
/// Shares `AppState.folderSourceClient` (`uploadConnectionsPerHost = 2`), preserves staged copies
/// across app restarts/upgrades, and emits advisory `sender_original_sha256` when already local.
///
/// Each journal's copies wait in their own folder, `send-queue/<folder name>`, and only the paired
/// journal's folder is ever read. Clearing moves `send-queue` aside before deleting it. `outbox`,
/// the folder earlier versions used, is never read.
actor MacPhotosOutbox: PhotosOutbox {
    struct QueuedEntry: Codable, Equatable, Sendable {
        let itemID: UUID
        let assetID: String
        let cloudID: String?
        let capturedAt: String?
        let senderOriginalSHA256: String?
        let queuedAt: Date
        var attempts: Int
        var nextAttemptAt: Date
        var refusalPaced: Bool
    }

    /// The open queue: whose copies it holds, and where.
    private struct Queue {
        let journal: String
        let folder: URL
    }

    private static let clearedPrefix = "cleared-"

    private let directory: URL
    private let journal: UploadClient
    private let serverURL: @Sendable () async -> String?
    private let admitSend: @Sendable () async -> Bool
    private let capabilityCheck: @Sendable () async -> [String]?
    /// The journal whose copies may be queued and sent now, if any.
    private let pairedJournal: @Sendable () async -> String?
    private let now: @Sendable () -> Date
    private let onOutcome: @MainActor @Sendable (String, PhotosOutboxDeliveryOutcome) -> Void
    private let onAttention: @MainActor @Sendable (String) -> Void
    private var onWaitingChanged: (@MainActor @Sendable (Int, Bool) -> Void)?

    private var entries: [UUID: QueuedEntry] = [:]
    private var queue: Queue?
    /// A clear that couldn't move the queue aside yet. While the app runs, nothing is opened until it has.
    private var clearOwed = false
    private var cachedCapability: PhotosIngestCapability = .unknown
    private var settledCount = 0
    private var inFlightCount = 0
    private var draining = false
    private var pendingDrain = false
    private var endpointHeld = false
    private var clearGeneration: UInt64 = 0
    private var lastUpdatedAt = Date()
    private static let retryLadderSeconds: [TimeInterval] = [5, 15, 60, 300]
    private static let refusalPaceSeconds: TimeInterval = 24 * 60 * 60

    init(
        directory: URL,
        journal: UploadClient,
        serverURL: @escaping @Sendable () async -> String?,
        admitSend: @escaping @Sendable () async -> Bool,
        capabilityCheck: @escaping @Sendable () async -> [String]?,
        pairedJournal: @escaping @Sendable () async -> String?,
        now: @escaping @Sendable () -> Date = Date.init,
        onOutcome: @escaping @MainActor @Sendable (String, PhotosOutboxDeliveryOutcome) -> Void,
        onAttention: @escaping @MainActor @Sendable (String) -> Void,
        onWaitingChanged: (@MainActor @Sendable (Int, Bool) -> Void)? = nil
    ) {
        self.directory = directory
        self.journal = journal
        self.serverURL = serverURL
        self.admitSend = admitSend
        self.capabilityCheck = capabilityCheck
        self.pairedJournal = pairedJournal
        self.now = now
        self.onOutcome = onOutcome
        self.onAttention = onAttention
        self.onWaitingChanged = onWaitingChanged
    }

    func setOnWaitingChanged(_ handler: (@MainActor @Sendable (Int, Bool) -> Void)?) {
        self.onWaitingChanged = handler
        if queue != nil {
            notifyWaitingChanged()
        }
    }

    private func notifyWaitingChanged() {
        guard let onWaitingChanged else { return }
        let count = entries.values.filter { !$0.refusalPaced }.count
        let hasRefused = entries.values.contains(where: \.refusalPaced)
        Task { @MainActor in onWaitingChanged(count, hasRefused) }
    }

    static func queuesFolder(in directory: URL) -> URL {
        directory.appendingPathComponent("send-queue", isDirectory: true)
    }

    /// A journal's own folder. The name is a digest, so any journal name makes a plain file name.
    static func folder(for journal: String, in directory: URL) -> URL {
        queuesFolder(in: directory)
            .appendingPathComponent(SHA256Digest.hex(Data(journal.utf8)), isDirectory: true)
    }

    /// Opens `journal`'s queue in place of any other. False leaves none open, to be tried again.
    private func open(_ journal: String) -> Bool {
        if queue?.journal == journal { return true }
        closeQueue()
        defer { notifyWaitingChanged() }
        let folder = Self.folder(for: journal, in: directory)
        let urls: [URL]
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        } catch {
            let cause = error as NSError
            Logger.upload.error("photos send queue could not be opened: \(cause.domain, privacy: .public) \(cause.code, privacy: .public)")
            return false
        }
        queue = Queue(journal: journal, folder: folder)
        let decoder = JSONDecoder()
        for url in urls where url.lastPathComponent.hasPrefix("tmp-") {
            try? FileManager.default.removeItem(at: url)
        }
        for url in urls where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url),
                  let entry = try? decoder.decode(QueuedEntry.self, from: data),
                  FileManager.default.fileExists(atPath: jpegURL(for: entry.itemID, in: folder).path)
            else {
                try? FileManager.default.removeItem(at: url)
                continue
            }
            entries[entry.itemID] = entry
        }
        for url in urls where url.pathExtension == "jpg" {
            let stem = url.deletingPathExtension().lastPathComponent
            guard let id = UUID(uuidString: stem), entries[id] != nil else {
                try? FileManager.default.removeItem(at: url)
                continue
            }
        }
        return true
    }

    /// Forgets the open queue and ends a drain still running for it. Its files stay.
    private func closeQueue() {
        clearGeneration &+= 1
        queue = nil
        entries.removeAll()
        cachedCapability = .unknown
        endpointHeld = false
        lastUpdatedAt = now()
    }

    func clearAll() {
        closeQueue()
        clearOwed = !discard(Self.queuesFolder(in: directory))
        notifyWaitingChanged()
    }

    /// Moves a folder aside, where nothing reads it, then deletes it. A missing folder counts as moved.
    private func discard(_ folder: URL) -> Bool {
        let aside = directory.appendingPathComponent("\(Self.clearedPrefix)\(UUID().uuidString)", isDirectory: true)
        guard rename(folder.path, aside.path) == 0 else {
            let code = errno
            if code == ENOENT { return true }
            Logger.upload.error("photos copies could not be cleared: errno \(code, privacy: .public)")
            return false
        }
        try? FileManager.default.removeItem(at: aside)
        return true
    }

    /// Deletes folders an earlier clear moved aside and couldn't delete.
    func deleteCleared() {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        ) else { return }
        for url in urls where url.lastPathComponent.hasPrefix(Self.clearedPrefix) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Discards the folder earlier versions used. Only the owner's own confirmed turn-off does this,
    /// not `clearQueued()`, which also runs when a journal reports Photos off.
    func discardEarlierCopies() {
        _ = discard(directory.appendingPathComponent("outbox", isDirectory: true))
    }

    func clearQueued() async {
        clearAll()
    }

    /// The one place a queue is opened. The engine asks this before it asks for photos, so while
    /// the queue can't be used no photo is asked for or exported.
    func awaitSpoolLoaded() async -> Bool {
        guard let journal = await pairedJournal() else { return false }
        if clearOwed { clearOwed = !discard(Self.queuesFolder(in: directory)) }
        guard !clearOwed else { return false }
        return open(journal)
    }

    func depth() async -> Int {
        entries.values.filter { !$0.refusalPaced }.count
    }

    func hasRefusedCopy() async -> Bool {
        entries.values.contains(where: \.refusalPaced)
    }

    func refusedItemIDs() async -> Set<UUID> {
        Set(entries.values.filter(\.refusalPaced).map(\.itemID))
    }

    func holds(assetID: String) async -> Bool {
        entries[PhotosOutboxWire.itemID(assetID: assetID)] != nil
    }

    /// Keeps a copy only while the paired journal's queue is open. Otherwise the copy is dropped, not
    /// thrown: the queue isn't failing, and the paired journal asks again for a photo it still wants.
    func stage(_ copy: PhotosOutboxCopy) async throws {
        let generation = clearGeneration
        let journal = await pairedJournal()
        guard generation == clearGeneration, let queue, queue.journal == journal else {
            Logger.upload.notice("photos copy not queued: the paired journal's send queue isn't open")
            return
        }
        let id = PhotosOutboxWire.itemID(assetID: copy.assetID)
        if entries[id] != nil { return }
        let current = now()
        let entry = QueuedEntry(
            itemID: id,
            assetID: copy.assetID,
            cloudID: copy.cloudID,
            capturedAt: copy.capturedAt,
            senderOriginalSHA256: copy.senderOriginalSHA256,
            queuedAt: current,
            attempts: 0,
            nextAttemptAt: current,
            refusalPaced: false
        )
        let encoded = try JSONEncoder().encode(entry)
        // The open queue's folder can be removed from outside the app.
        try FileManager.default.createDirectory(at: queue.folder, withIntermediateDirectories: true)
        try copy.jpeg.write(to: jpegURL(for: id, in: queue.folder), options: .atomic)
        try encoded.write(to: metaURL(for: id, in: queue.folder), options: .atomic)
        entries[id] = entry
        lastUpdatedAt = current
        notifyWaitingChanged()
    }

    func ingestCapability() async -> PhotosIngestCapability {
        if let caps = await capabilityCheck() {
            let listed = caps.contains(PhotosLibraryWire.macCapability)
                && caps.contains(PhotosOutboxWire.capability)
            cachedCapability = listed ? .listed : .notListed
        }
        return cachedCapability
    }

    func kick() async {
        pendingDrain = true
        guard !draining else { return }
        draining = true
        defer { draining = false }
        while pendingDrain && !Task.isCancelled {
            pendingDrain = false
            await drainReady()
        }
    }

    func sendProgress() async -> PhotosSendProgress {
        let current = now()
        let waiting = entries.values.filter { !$0.refusalPaced }.count
        let soonest = entries.values
            .filter { !$0.refusalPaced && $0.nextAttemptAt > current }
            .map { $0.nextAttemptAt.timeIntervalSince(current) }
            .min()
        return PhotosSendProgress(
            settled: settledCount,
            inFlight: inFlightCount,
            photosWaiting: waiting,
            endpointHeld: endpointHeld,
            retryDueIn: soonest,
            queueStarting: queue == nil
        )
    }

    /// Admits a send only from the queue the drain started with, while it is the paired journal's.
    private func admits(_ generation: UInt64) async -> Bool {
        guard await admitSend() else { return false }
        let journal = await pairedJournal()
        return generation == clearGeneration && queue != nil && queue?.journal == journal
    }

    private func drainReady() async {
        guard let folder = queue?.folder else { return }
        let generation = clearGeneration
        let current = now()
        let ready = entries.values
            .filter { $0.nextAttemptAt <= current }
            .sorted { $0.queuedAt < $1.queuedAt }
        guard !ready.isEmpty else {
            endpointHeld = false
            return
        }
        let admitted = await admits(generation)
        guard clearGeneration == generation else { return }
        let base = admitted ? await serverURL() : nil
        guard clearGeneration == generation else { return }
        guard admitted, let base else {
            endpointHeld = true
            lastUpdatedAt = now()
            return
        }
        endpointHeld = false

        for entry in ready {
            guard !Task.isCancelled, clearGeneration == generation else { return }
            guard entries[entry.itemID] != nil else { continue }
            let itemAdmitted = await admits(generation)
            guard clearGeneration == generation else { return }
            guard itemAdmitted else {
                endpointHeld = true
                return
            }
            guard entries[entry.itemID] != nil else { continue }
            let fileURL = jpegURL(for: entry.itemID, in: folder)
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                removeEntry(entry.itemID)
                continue
            }
            let staging = folder.appendingPathComponent("tmp-\(entry.itemID.uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            let namedJPEG = staging.appendingPathComponent(PhotosOutboxWire.filename)
            let bodyURL = staging.appendingPathComponent("body")
            defer { try? FileManager.default.removeItem(at: staging) }
            do {
                if FileManager.default.fileExists(atPath: namedJPEG.path) {
                    try FileManager.default.removeItem(at: namedJPEG)
                }
                try FileManager.default.copyItem(at: fileURL, to: namedJPEG)
            } catch {
                continue
            }

            let created = PhotosOutboxWire.createdAt(capturedAt: entry.capturedAt, now: now())
            let tz = TimeZone.current
            let placement = Self.placement(for: created, timeZone: tz)
            var photoObj: [String: IngestJSONValue] = [
                "v": .integer(1),
                "asset_id": .string(entry.assetID),
            ]
            if let cloudID = entry.cloudID, !cloudID.isEmpty {
                photoObj["cloud_id"] = .string(cloudID)
            }
            if let sha = entry.senderOriginalSHA256, FolderPhotoWire.isSHA256Hex(sha) {
                photoObj["sender_original_sha256"] = .string(sha)
            }
            let metadata: [String: IngestJSONValue] = [
                "platform": .string("macos"),
                "started_at": .string(ISO8601DateFormatter().string(from: created)),
                "duration_s": .integer(1),
                "sources": .array([.string(PhotosLibraryWire.sourceKey)]),
                "tz": .string(tz.identifier),
                "utc_offset_seconds": .integer(placement.offsetSeconds),
                "photo": .object(photoObj),
            ]

            inFlightCount += 1
            let reply = await journal.uploadFolderFilesRaw(
                [namedJPEG],
                serverURL: base,
                day: placement.day,
                segment: placement.segment,
                metadata: metadata,
                source: PhotosLibraryWire.sourceKey,
                bodyURL: bodyURL,
                isCurrent: { await self.admits(generation) }
            )
            inFlightCount = max(0, inFlightCount - 1)
            guard clearGeneration == generation else { return }
            let doneAt = now()
            lastUpdatedAt = doneAt

            guard let reply else {
                rescheduleTransient(entry.itemID, now: doneAt)
                endpointHeld = true
                return
            }

            if (200..<300).contains(reply.statusCode) {
                removeEntry(entry.itemID)
                settledCount += 1
                await onOutcome(entry.assetID, .delivered)
            } else if Self.isRemovedInJournal(statusCode: reply.statusCode, data: reply.data) {
                removeEntry(entry.itemID)
                settledCount += 1
                await onOutcome(entry.assetID, .removedInJournal)
            } else if Self.isTransientStatus(reply.statusCode) {
                rescheduleTransient(entry.itemID, now: doneAt)
                if reply.statusCode == 503 || reply.statusCode == 429 {
                    endpointHeld = true
                    return
                }
            } else {
                paceRefusal(entry.itemID, now: doneAt)
                await onAttention(entry.assetID)
            }
        }
    }

    private func rescheduleTransient(_ id: UUID, now: Date) {
        guard let folder = queue?.folder, var entry = entries[id] else { return }
        let idx = min(entry.attempts, Self.retryLadderSeconds.count - 1)
        entry.attempts += 1
        entry.nextAttemptAt = now.addingTimeInterval(Self.retryLadderSeconds[idx])
        entries[id] = entry
        if let data = try? JSONEncoder().encode(entry) {
            try? data.write(to: metaURL(for: id, in: folder), options: .atomic)
        }
    }

    private func paceRefusal(_ id: UUID, now: Date) {
        guard let folder = queue?.folder, var entry = entries[id] else { return }
        entry.attempts += 1
        entry.refusalPaced = true
        entry.nextAttemptAt = now.addingTimeInterval(Self.refusalPaceSeconds)
        entries[id] = entry
        if let data = try? JSONEncoder().encode(entry) {
            try? data.write(to: metaURL(for: id, in: folder), options: .atomic)
        }
        notifyWaitingChanged()
    }

    private func removeEntry(_ id: UUID) {
        entries.removeValue(forKey: id)
        if let folder = queue?.folder {
            try? FileManager.default.removeItem(at: metaURL(for: id, in: folder))
            try? FileManager.default.removeItem(at: jpegURL(for: id, in: folder))
        }
        notifyWaitingChanged()
    }

    private func metaURL(for id: UUID, in folder: URL) -> URL {
        folder.appendingPathComponent("\(id.uuidString).json")
    }

    private func jpegURL(for id: UUID, in folder: URL) -> URL {
        folder.appendingPathComponent("\(id.uuidString).jpg")
    }

    private static func isTransientStatus(_ code: Int) -> Bool {
        code == 401 || code == 403 || code == 408 || code == 429 || code >= 500
    }

    static func isRemovedInJournal(statusCode: Int, data: Data) -> Bool {
        if statusCode == 410 { return true }
        guard statusCode == 400 || statusCode == 404 || statusCode == 409 || statusCode == 422 else {
            return false
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        if let ack = obj["pixel_receipt_ack"] as? [String: Any],
           (ack["client_class"] as? String)?.lowercased() == "not_wanted" {
            return true
        }
        let tokens = [obj["reason_code"], obj["error"], obj["code"], obj["reason"], obj["message"]]
            .compactMap { ($0 as? String)?.lowercased() }
            .joined(separator: " ")
        return tokens.contains("photo_not_wanted")
            || tokens.contains("segment_removed")
            || tokens.contains("missing selected photo")
            || tokens.contains("not_wanted")
            || tokens.contains("selection_changed")
            || tokens.contains("not selected")
    }

    private static func placement(for date: Date, timeZone: TimeZone) -> (day: String, segment: String, offsetSeconds: Int) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let day = String(
            format: "%04d%02d%02d",
            comps.year ?? 2026,
            comps.month ?? 1,
            comps.day ?? 1
        )
        let segment = String(
            format: "%02d%02d%02d_0",
            comps.hour ?? 0,
            comps.minute ?? 0,
            comps.second ?? 0
        )
        return (day, segment, timeZone.secondsFromGMT(for: date))
    }
}

/// Mac Photo Library source coordinator (`macOS 15.0+`, no OS 27 gate).
/// Reuses `SolstonePhotosCore.PhotosLibraryEngine`, `SolstonePhotoKit.PhotoKitLibrary`,
/// `AppState.folderSourceClient`, `FolderSyncWorker`, `MacCloudDownloadPolicy`, and
/// `ProcessInfo.beginActivity`.
@MainActor @Observable
final class MacPhotosLibrarySource {
    private(set) var snapshot = MacPhotosSnapshot.notSetUp
    private(set) var availability: PhotosLibraryAvailabilityState = .available
    private var outboxWaitingCount: Int = 0
    private var outboxHasRefusedCopy: Bool = false

    private let engine: PhotosLibraryEngine
    private let media: MacPhotosMediaAdapter
    private let outbox: MacPhotosOutbox?
    private let cloudPolicy: MacCloudDownloadPolicy?
    private let allowCloudFlag: OSAllocatedUnfairLock<Bool>
    private let ownerPaused: @MainActor () -> Bool
    private let paired: @MainActor () -> Bool
    private let syncPaused: @MainActor () -> Bool
    private let runsLoop: Bool

    private let worker = FolderSyncWorker()
    private var workspaceObservers: [NSObjectProtocol] = []
    private var mediaObserversInstalled = false
    private var changeListenerInstalled = false
    private var observingEngine = false
    private let pauseHold: MacPhotosPauseHold?
    /// What `engine` was last told. It starts in the foreground.
    private var engineInForeground = true
    private var shuttingDown = false
    /// `start()` clears `shuttingDown` when a failed update starts the source again, so a tick that
    /// waited through both compares this.
    private var shutdownCount = 0
    private var isSleeping = false
    private var pendingScanAfterResume = false
    private var pendingScanGeneration: UInt64 = 0
    private var explicitRefreshPending = false
    private var lastOffPassHadNoServer = false
    private let hasServerURL: @Sendable () async -> Bool

    /// Shared active-read gate for the worker loop and direct Settings/tile actions.
    /// Passive `PHPhotoLibraryAvailabilityObserver` callbacks remain active even when false.
    private var allowsActiveRead: Bool {
        !shuttingDown && paired() && !ownerPaused() && !syncPaused() && !isSleeping
    }

    var hasPendingScanAfterResume: Bool {
        pendingScanAfterResume
    }

    internal var workerLastScheduleForTesting: FolderSyncSchedule? { worker.lastScheduleForTesting }
    internal var workerTurnCountForTesting: Int { worker.turnCountForTesting }

    init(
        engine: PhotosLibraryEngine,
        media: MacPhotosMediaAdapter,
        outbox: MacPhotosOutbox? = nil,
        pauseHold: MacPhotosPauseHold? = nil,
        cloudPolicy: MacCloudDownloadPolicy? = nil,
        allowCloudFlag: OSAllocatedUnfairLock<Bool> = OSAllocatedUnfairLock(initialState: true),
        ownerPaused: @escaping @MainActor () -> Bool,
        paired: @escaping @MainActor () -> Bool,
        syncPaused: @escaping @MainActor () -> Bool,
        hasServerURL: @escaping @Sendable () async -> Bool = { true },
        runsLoop: Bool = true
    ) {
        self.engine = engine
        self.media = media
        self.outbox = outbox
        self.pauseHold = pauseHold
        self.cloudPolicy = cloudPolicy
        self.allowCloudFlag = allowCloudFlag
        self.ownerPaused = ownerPaused
        self.paired = paired
        self.syncPaused = syncPaused
        self.hasServerURL = hasServerURL
        self.runsLoop = runsLoop
        self.availability = media.libraryAvailability()
        self.engine.isPaired = paired
        pauseHold?.isStillWanted = { [weak self] in self?.mayScan ?? false }
        self.media.setCompletedFullScanReader { @MainActor [weak engine] in
            guard let engine,
                  !engine.isScanning,
                  engine.document.scanComplete
            else { return nil }
            return engine.document.lastFullScanAt
        }
        publishSnapshot()
    }

    /// Whose copies the send queue may hold and send: the paired journal's, while Photos is on.
    static func queueJournal(engine: PhotosLibraryEngine?, pairedJournal: @MainActor () -> String?) -> String? {
        guard let engine, engine.document.enabled else { return nil }
        return pairedJournal()
    }

    static func make(
        appSupportDirectory: URL,
        journal: UploadClient,
        resolver: HomeBaseURLResolver,
        ownerPaused: @escaping @MainActor () -> Bool,
        paired: @escaping @MainActor () -> Bool,
        pairedJournal: @escaping @MainActor () -> String?,
        syncPaused: @escaping @MainActor () -> Bool,
        sourceTotals: SourceTotals? = nil,
        reportDelivery: @escaping @Sendable () async -> Void = {}
    ) -> MacPhotosLibrarySource {
        let stateDir = appSupportDirectory.appendingPathComponent("Solstone/photos-library", isDirectory: true)
        let store = PhotosLibraryStore(fileURL: stateDir.appendingPathComponent("state.json"))
        let rawPhotoKit = PhotoKitLibrary(loggerSubsystem: "app.solstone.observer")
        let media = MacPhotosMediaAdapter(inner: rawPhotoKit, stateDirectory: stateDir)
        let serverURL: @Sendable () async -> String? = {
            guard case .url(let url) = await resolver.resolve() else { return nil }
            return url
        }
        let admitSend: @Sendable () async -> Bool = {
            await MainActor.run { paired() && !syncPaused() }
        }
        let allowAutoSend: @Sendable () async -> Bool = {
            await MainActor.run { paired() && !syncPaused() && !ownerPaused() }
        }
        let pauseHold = MacPhotosPauseHold(ownerPaused: ownerPaused, pairedJournal: pairedJournal)
        let transport = MacPhotosLibraryTransport(
            journal: journal,
            serverURL: serverURL,
            admitSend: admitSend,
            pauseHold: pauseHold
        )
        let allowCloudFlag = OSAllocatedUnfairLock(initialState: false)
        let cloudPolicy = MacCloudDownloadPolicy()

        @MainActor final class EngineBox { weak var engine: PhotosLibraryEngine? }
        let engineBox = EngineBox()
        let outbox = MacPhotosOutbox(
            directory: stateDir,
            journal: journal,
            serverURL: serverURL,
            admitSend: allowAutoSend,
            capabilityCheck: { await transport.capabilities() },
            pairedJournal: {
                await MainActor.run {
                    MacPhotosLibrarySource.queueJournal(engine: engineBox.engine, pairedJournal: pairedJournal)
                }
            },
            onOutcome: { assetID, outcome in
                engineBox.engine?.noteOutboxDelivered(assetID: assetID, outcome: outcome)
            },
            onAttention: { assetID in
                engineBox.engine?.noteOutboxAttention(assetID: assetID)
            }
        )

        let engine = PhotosLibraryEngine(
            media: media,
            store: store,
            transport: transport,
            onPhotoRecorded: { assetID, at in
                _ = sourceTotals?.applyPhoto(assetID: assetID, at: at)
                Task { await reportDelivery() }
            },
            deviceNameProvider: { Host.current().localizedName ?? "Mac" },
            deviceKind: "mac",
            allowICloudDownloadProvider: { allowCloudFlag.withLock { $0 } },
            outbox: outbox,
            loggerSubsystem: "app.solstone.observer"
        )
        engineBox.engine = engine

        let source = MacPhotosLibrarySource(
            engine: engine,
            media: media,
            outbox: outbox,
            pauseHold: pauseHold,
            cloudPolicy: cloudPolicy,
            allowCloudFlag: allowCloudFlag,
            ownerPaused: ownerPaused,
            paired: paired,
            syncPaused: syncPaused,
            hasServerURL: { await serverURL() != nil }
        )
        cloudPolicy.onHoldReasonChanged = { [weak source] reason in
            source?.allowCloudFlag.withLock { $0 = (reason == nil) }
            if reason == nil {
                source?.nudge()
            }
        }
        return source
    }

    func start() async {
        shuttingDown = false
        cloudPolicy?.start()
        if let cloudPolicy {
            let allowed = (cloudPolicy.holdReason == nil)
            allowCloudFlag.withLock { $0 = allowed }
        }
        availability = media.libraryAvailability()
        if availability == .switchingSystemLibrary {
            armSwitchGuard()
        }
        installMediaObserversIfAllowed()
        if media.photosAccess() == .full && engine.document.enabled {
            media.setPhotosLibraryObserving(true)
        }
        installWorkspaceObservers()
        startEngineObservation()
        if let outbox {
            await outbox.deleteCleared()
            // Finish a turn-off the last launch saved but may not have completed.
            if engine.document.pendingJournalTurnOff {
                await outbox.discardEarlierCopies()
            }
            if engine.document.everEnabled && !engine.document.enabled {
                await outbox.clearAll()
            }
            _ = await outbox.awaitSpoolLoaded()
            outboxWaitingCount = await outbox.depth()
            outboxHasRefusedCopy = await outbox.hasRefusedCopy()
            await outbox.setOnWaitingChanged { [weak self] count, hasRefused in
                guard let self,
                      self.outboxWaitingCount != count || self.outboxHasRefusedCopy != hasRefused
                else { return }
                self.outboxWaitingCount = count
                self.outboxHasRefusedCopy = hasRefused
                self.publishSnapshot()
            }
        }
        publishSnapshot()

        guard runsLoop, !shuttingDown else { return }
        worker.start { [weak self] () -> FolderSyncSchedule in
            guard let self else { return .stop }
            await self.tick()
            return self.nextWorkerSchedule
        }
    }

    private var nextWorkerSchedule: FolderSyncSchedule {
        guard !shuttingDown else { return .stop }
        let offWithNoPendingWork = !engine.document.enabled
            && !pendingScanAfterResume
            && engine.document.pendingJournalPause == nil
            && !engine.document.pendingJournalTurnOff
            && outboxWaitingCount == 0
        if offWithNoPendingWork {
            if !allowsActiveRead {
                return .park
            }
            let capabilitySettled = engine.capability == .notListed
                || (engine.capability == .listed && engine.journalSummary != nil)
            if !explicitRefreshPending
                && media.photosAccess() == engine.access
                && (lastOffPassHadNoServer || capabilitySettled) {
                return .park
            }
        }
        return snapshot.busy ? .after(.seconds(15)) : .after(.seconds(60))
    }

    /// Adds the change listener at once (it only joins a list; PhotoKit change registration is
    /// `setPhotosLibraryObserving`, gated on full access), and registers the PhotoKit
    /// availability observer once access is granted, never before: registering it while access
    /// is undecided makes PhotoKit prompt synchronously on the main thread. Called at start,
    /// after the owner's own request is answered, and on each tick (access granted later in
    /// System Settings).
    private func installMediaObserversIfAllowed() {
        if !changeListenerInstalled {
            changeListenerInstalled = true
            media.addPhotosLibraryOnChange { [weak self] in
                Task { @MainActor in
                    self?.nudge()
                }
            }
        }
        guard !mediaObserversInstalled, media.photosAccess().allowsPhotoKitContact else { return }
        mediaObserversInstalled = true
        media.addPhotosLibraryAvailabilityOnChange { [weak self] next in
            Task { @MainActor in
                self?.handleAvailabilityChange(next)
            }
        }
    }

    func shutdown() {
        shuttingDown = true
        shutdownCount += 1
        pendingScanGeneration &+= 1
        pendingScanAfterResume = false
        observingEngine = false
        worker.stop()
        cloudPolicy?.stop()
        media.setPhotosLibraryObserving(false)
        removeWorkspaceObservers()
        setEngineForeground(false)
    }

    /// Whether a scan that waited through a pause may go on: Photos is still on and not paused by
    /// itself, here or in the journal, and this Mac may still read the library.
    private var mayScan: Bool {
        let document = engine.document
        return !shuttingDown && paired() && media.photosAccess() == .full
            && document.enabled && !document.paused
            && document.pendingJournalPause == nil && !document.pendingJournalTurnOff
    }

    /// The engine ends its running work whenever this changes, so a request waiting for that work ends too.
    private func setEngineForeground(_ active: Bool) {
        if engineInForeground != active {
            engineInForeground = active
            pauseHold?.endWork()
        }
        engine.setForegroundActive(active)
    }

    /// Puts the engine in the background because this Mac may not read now. A pause alone leaves a
    /// running scan as it is: its next request waits, and it carries on afterwards.
    private func stopReading() {
        let onlyPaused = ownerPaused() && !shuttingDown && paired() && !syncPaused() && !isSleeping
        if onlyPaused, pauseHold != nil, engine.isScanning { return }
        setEngineForeground(false)
    }

    /// Keeps the owner's scan until this Mac may read again, when Photos access is already granted. It
    /// reads nothing now, and leaves a first Photos prompt for when the owner is back.
    private func deferScan() {
        setEngineForeground(false)
        if media.photosAccess() == .full {
            pendingScanGeneration &+= 1
            pendingScanAfterResume = true
        }
        publishSnapshot()
    }

    func nudge() {
        pauseHold?.recheck()
        explicitRefreshPending = true
        lastOffPassHadNoServer = false
        publishSnapshot()
        guard !shuttingDown else { return }
        worker.wake()
    }

    func turnOnOrScan() async {
        lastOffPassHadNoServer = false
        guard paired(), !shuttingDown else {
            publishSnapshot()
            return
        }
        guard allowsActiveRead else {
            deferScan()
            return
        }
        await performActiveTurnOnOrScan(preserveOnTransientFailure: false)
        worker.wake()
    }

    private func performActiveTurnOnOrScan(preserveOnTransientFailure: Bool) async {
        let generation = pendingScanGeneration
        availability = await media.refreshAvailability()
        guard pendingScanGeneration == generation, !shuttingDown else { return }
        guard allowsActiveRead else {
            if paired() { deferScan() }
            return
        }
        guard availability == .available else {
            if availability == .switchingSystemLibrary { armSwitchGuard() }
            setEngineForeground(false)
            publishSnapshot()
            return
        }
        await withBackgroundActivity(reason: "solstone photos library setup") {
            // The owner's action: an undecided Mac asks here, asynchronously (the engine awaits
            // `requestPhotosAccess()`), and a denied or restricted answer leaves the source off.
            _ = await self.engine.enableAndScan()
            self.installMediaObserversIfAllowed()
            if self.pendingScanGeneration == generation {
                // Keep a deferred scan queued across transient offline capability checks
                // (`capability == .unknown` with Photos still disabled), while clearing once
                // enabled (engine owns durable retry), unsupported (`.notListed`), or denied.
                self.pendingScanAfterResume = preserveOnTransientFailure
                    && !self.engine.document.enabled
                    && self.engine.capability == .unknown
                    && self.media.photosAccess() == .full
                    && !self.shuttingDown
                    && self.paired()
                // A scan that never began because this Mac may not read now is still the owner's wish.
                if !self.allowsActiveRead, self.mayScan,
                   !self.engine.document.scanComplete, !self.engine.document.pendingRecoveryScan {
                    self.pendingScanAfterResume = true
                }
            }
            if self.media.photosAccess() == .full && self.engine.document.enabled {
                self.media.setPhotosLibraryObserving(true)
            }
            self.availability = self.media.libraryAvailability()
            self.reconcileSwitchGuardAfterPass()
            self.publishSnapshot()
        }
    }

    private func discardEarlierCopies() async {
        await outbox?.discardEarlierCopies()
    }

    func turnOff() async {
        guard !shuttingDown else { return }
        pendingScanGeneration &+= 1
        pendingScanAfterResume = false
        // Off is saved first: the discard starts on this actor, which the engine holds until it has
        // saved. If the app stops before these are gone, the next launch discards them.
        async let discarded: Void = discardEarlierCopies()
        // The engine waits for a running scan to end before it tells the journal.
        pauseHold?.endWork()
        await engine.turnOffWithJournalSync()
        await discarded
        if !engine.document.enabled && !Task.isCancelled {
            media.resetPersistedIdentity()
        }
        availability = media.libraryAvailability()
        publishSnapshot()
        worker.wake()
    }

    func setTile(on: Bool) async {
        guard !shuttingDown else { return }
        if !on {
            pendingScanGeneration &+= 1
            pendingScanAfterResume = false
        }
        guard engine.document.enabled, !engine.document.pendingJournalTurnOff else {
            publishSnapshot()
            return
        }
        let generation = pendingScanGeneration
        let canRunForeground: Bool
        if allowsActiveRead {
            if on {
                availability = await media.refreshAvailability()
                guard pendingScanGeneration == generation,
                      !shuttingDown,
                      engine.document.enabled,
                      !engine.document.pendingJournalTurnOff
                else {
                    publishSnapshot()
                    return
                }
                if availability == .switchingSystemLibrary {
                    armSwitchGuard()
                }
                canRunForeground = (availability == .available)
            } else {
                canRunForeground = true
            }
        } else {
            canRunForeground = false
        }
        // When paused, sleeping, unpaired, or unavailable, keep foregroundActive false so
        // engine.resume()/pauseWithJournalSync() persists the owner's explicit pendingJournalPause
        // choice without probing PhotoKit or running discovery until the gate re-opens.
        setEngineForeground(canRunForeground)
        // Either choice ends a running scan, also when the engine was in the background already.
        pauseHold?.endWork()
        if on {
            await engine.resume()
        } else {
            await engine.pauseWithJournalSync()
        }
        availability = media.libraryAvailability()
        if canRunForeground {
            reconcileSwitchGuardAfterPass()
        }
        publishSnapshot()
        worker.wake()
    }

    func checkNow() async {
        guard allowsActiveRead else {
            stopReading()
            publishSnapshot()
            return
        }
        guard engine.document.enabled, !engine.document.pendingJournalTurnOff else {
            publishSnapshot()
            return
        }
        let generation = pendingScanGeneration
        availability = await media.refreshAvailability()
        guard pendingScanGeneration == generation,
              !shuttingDown,
              engine.document.enabled,
              !engine.document.pendingJournalTurnOff
        else {
            publishSnapshot()
            return
        }
        guard availability == .available else {
            if availability == .switchingSystemLibrary { armSwitchGuard() }
            publishSnapshot()
            return
        }
        setEngineForeground(true)
        await withBackgroundActivity(reason: "solstone photos library check") {
            await self.engine.checkNow()
            if self.engine.document.enabled && !self.engine.document.pendingJournalTurnOff {
                await self.outbox?.kick()
            }
            self.availability = self.media.libraryAvailability()
            self.reconcileSwitchGuardAfterPass()
            self.publishSnapshot()
        }
    }

    /// Resets per-journal state on pairing a new journal (never clears existing Photos TCC access).
    func restartFirstSetup() async {
        pendingScanGeneration &+= 1
        pendingScanAfterResume = false
        lastOffPassHadNoServer = false
        media.resetPersistedIdentity()
        await outbox?.clearAll()
        pauseHold?.endWork()
        engine.restartFirstSetup()
        media.setPhotosLibraryObserving(false)
        publishSnapshot()
        if !shuttingDown {
            worker.wake()
        }
    }

    @MainActor
    static func openSystemSettings() {
        PermissionCompanionCoordinator.shared.openSystemSettings(
            for: .photos,
            appState: AppState.shared
        )
    }

    /// Exposed for unit tests to drive availability transitions deterministically.
    func handleAvailabilityChange(_ next: PhotosLibraryAvailabilityState) {
        availability = next
        if next == .switchingSystemLibrary {
            armSwitchGuard()
        }
        publishSnapshot()
        if next == .available {
            worker.wake()
        }
    }

    private func setAvailability(_ next: PhotosLibraryAvailabilityState) {
        if availability != next {
            availability = next
        }
    }

    /// Whether a tick that has been waiting may still start work. After a shutdown it may not, even if
    /// the source has started again: that start has its own ticks.
    private func mayStillStart(shutdownsBefore: Int) -> Bool {
        guard shutdownCount == shutdownsBefore else { return false }
        guard allowsActiveRead else {
            stopReading()
            publishSnapshot()
            return false
        }
        return true
    }

    func tick() async {
        guard !shuttingDown else { return }
        let shutdownsBefore = shutdownCount
        installMediaObserversIfAllowed()
        // Passive observer/cached availability check first (zero PhotoKit metadata fetches).
        setAvailability(media.libraryAvailability())
        if availability == .switchingSystemLibrary && engine.document.enabled {
            armSwitchGuard()
            publishSnapshot()
            return
        }
        // Whole-computer pause, sync pause, sleep, or unpairing stops this Mac's PhotoKit probing,
        // scanning, & answering WITHOUT pausing the journal's photos source, so an iPhone on the
        // same library keeps answering and passive availability notifications remain active.
        guard allowsActiveRead else {
            if !engine.document.enabled && !pendingScanAfterResume {
                explicitRefreshPending = false
            }
            stopReading()
            publishSnapshot()
            return
        }
        let explicitRefresh = explicitRefreshPending
        explicitRefreshPending = false
        if pendingScanAfterResume {
            await performActiveTurnOnOrScan(preserveOnTransientFailure: true)
            guard mayStillStart(shutdownsBefore: shutdownsBefore),
                  availability == .available || engine.document.pendingJournalTurnOff
            else { return }
        }
        if engine.document.enabled && (!engine.document.paused || availability != .available) {
            setAvailability(await media.refreshAvailability())
            if availability == .switchingSystemLibrary && engine.document.enabled {
                armSwitchGuard()
                publishSnapshot()
                return
            }
        }
        guard mayStillStart(shutdownsBefore: shutdownsBefore) else { return }
        // On macOS library unavailability (3114, 3142, 5423, no system library), skip leasing and
        // scanning cleanly so no failure streak builds and no journal attention is raised.
        if engine.document.enabled && availability != .available {
            setEngineForeground(false)
            publishSnapshot()
            return
        }
        // When Photos is OFF and settled (capability known — with dashboard state read at least
        // once when .listed — no pending pause or turn-off sync, no queued outbox copies, TCC
        // access unchanged, and not an explicit wake/page-open/reconnect), avoid periodic journal
        // HTTP polling and background activity assertions.
        let capabilitySettled = engine.capability == .notListed
            || (engine.capability == .listed && engine.journalSummary != nil)
        if !engine.document.enabled
            && !explicitRefresh
            && capabilitySettled
            && engine.document.pendingJournalPause == nil
            && !engine.document.pendingJournalTurnOff
            && outboxWaitingCount == 0
            && media.photosAccess() == engine.access {
            setEngineForeground(false)
            publishSnapshot()
            return
        }
        if !engine.document.enabled
            && !capabilitySettled
            && engine.document.pendingJournalPause == nil
            && !engine.document.pendingJournalTurnOff
            && outboxWaitingCount == 0 {
            let serverReachable = await hasServerURL()
            guard mayStillStart(shutdownsBefore: shutdownsBefore) else { return }
            if !serverReachable {
                lastOffPassHadNoServer = true
                if media.photosAccess() != engine.access {
                    setEngineForeground(true)
                    defer { setEngineForeground(false) }
                    await engine.foreground()
                } else {
                    setEngineForeground(false)
                }
                publishSnapshot()
                return
            }
            lastOffPassHadNoServer = false
        } else if !engine.document.enabled {
            lastOffPassHadNoServer = false
        }
        if media.photosAccess() == .full && engine.document.enabled {
            media.setPhotosLibraryObserving(true)
        }
        // Bringing the engine forward would end a scan the owner started. That scan wakes the loop when
        // it is done.
        if engine.isScanning, !engineInForeground {
            publishSnapshot()
            return
        }
        setEngineForeground(true)
        await withBackgroundActivity(reason: "solstone photos library sync") {
            if !self.engine.document.pendingJournalTurnOff {
                // A paused source runs no pass, so a queue that couldn't open earlier opens here.
                // A pass already running keeps the queue it opened.
                if !self.engine.isSyncingCopies {
                    _ = await self.outbox?.awaitSpoolLoaded()
                }
                await self.outbox?.kick()
                guard self.mayStillStart(shutdownsBefore: shutdownsBefore) else { return }
            }
            if self.engine.document.enabled {
                if self.media.isSwitchGuardActive {
                    await self.engine.libraryChanged()
                    guard self.mayStillStart(shutdownsBefore: shutdownsBefore) else { return }
                    self.setAvailability(self.media.libraryAvailability())
                    self.reconcileSwitchGuardAfterPass()
                }
                await self.engine.foreground()
                if !self.engine.document.pendingJournalTurnOff {
                    await self.outbox?.kick()
                }
            } else {
                // Discover initial capability, sync pending pause or turn-off state, or answer explicit refresh.
                await self.engine.foreground()
            }
            self.setAvailability(self.media.libraryAvailability())
            self.reconcileSwitchGuardAfterPass()
            self.publishSnapshot()
        }
    }

    private func armSwitchGuard() {
        guard engine.document.enabled else { return }
        media.armLibrarySwitchGuard()
    }

    private func reconcileSwitchGuardAfterPass() {
        guard availability == .available,
              !engine.isScanning,
              engine.document.scanComplete
        else { return }
        media.reconcileCompletedFullScan(lastFullScanAt: engine.document.lastFullScanAt)
    }

    private func startEngineObservation() {
        guard !shuttingDown, !observingEngine else { return }
        observingEngine = true
        trackNextEngineChange()
    }

    private func trackNextEngineChange() {
        guard !shuttingDown, observingEngine else { return }
        withObservationTracking {
            _ = engine.access
            _ = engine.capability
            _ = engine.document
            _ = engine.isScanning
            _ = engine.isSyncingCopies
            _ = engine.scanChecked
            _ = engine.scanTotal
            _ = engine.journalSummary
            _ = engine.lastPromptResult
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.shuttingDown, self.observingEngine else { return }
                self.publishSnapshot()
                self.trackNextEngineChange()
            }
        }
    }

    private func removeWorkspaceObservers() {
        let ws = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            ws.removeObserver(observer)
        }
        workspaceObservers.removeAll()
    }

    /// Exposed for unit tests to exercise the sleep/wake gate deterministically.
    func handleSleepStateChange(sleeping: Bool) {
        isSleeping = sleeping
        if sleeping {
            setEngineForeground(false)
            publishSnapshot()
        } else {
            nudge()
        }
    }

    private func installWorkspaceObservers() {
        guard runsLoop else { return }
        removeWorkspaceObservers()
        let ws = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(ws.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleSleepStateChange(sleeping: true)
            }
        })
        workspaceObservers.append(ws.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleSleepStateChange(sleeping: false)
            }
        })
        workspaceObservers.append(ws.addObserver(
            forName: NSWorkspace.didMountNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let refreshed = self.media.libraryAvailability()
                if refreshed != self.availability {
                    self.handleAvailabilityChange(refreshed)
                }
            }
        })
    }

    private func withBackgroundActivity(reason: String, _ work: @escaping @MainActor () async -> Void) async {
        let token = ProcessInfo.processInfo.beginActivity(
            options: [.background, .suddenTerminationDisabled],
            reason: reason
        )
        defer { ProcessInfo.processInfo.endActivity(token) }
        await work()
    }

    func publishSnapshot() {
        let next = MacPhotosSnapshot.resolve(
            paired: paired(),
            access: engine.access,
            capability: engine.capability,
            availability: availability,
            document: engine.document,
            isScanning: engine.isScanning,
            isSyncingCopies: engine.isSyncingCopies,
            scanChecked: engine.scanChecked,
            scanTotal: engine.scanTotal,
            journal: engine.journalSummary,
            lastPromptResult: engine.lastPromptResult,
            ownerPaused: ownerPaused(),
            switchingLibraryGuard: media.isSwitchGuardActive,
            outboxWaitingCount: outboxWaitingCount,
            outboxHasRefusedCopy: outboxHasRefusedCopy,
            libraryHoldsMore: engine.holdsUncounted
        )
        if next != snapshot {
            snapshot = next
        }
    }
}
