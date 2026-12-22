// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import SolstoneSPL

public enum PairingCredentialStoreError: Error, Equatable, Sendable {
    case staleGeneration
    case noPairingFound
    case underlying(String)
}

public protocol PairingStoring: Sendable {
    func load() throws -> StoredPairing?
    func save(_ pairing: StoredPairing) throws
    func delete() throws
    func loadCarriedPairingRecord() throws -> CarriedPairingRecord
    func saveCarriedPairingRecord(_ record: CarriedPairingRecord) throws
    #if SOLSTONE_SPL2
    var keyedSlot: KeyedPairingSlot? { get }
    #endif
}

#if SOLSTONE_SPL2
public extension PairingStoring {
    var keyedSlot: KeyedPairingSlot? { nil }
}
#endif

/// Memory-backed credential storage for snapshot and preview compositions.
/// Those never read or write a real keychain.
final class InMemoryPairingStore: PairingStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var pairing: StoredPairing?
    private var record = CarriedPairingRecord.empty
    #if SOLSTONE_SPL2
    let keyedBacking: InMemoryKeyedBacking
    let keyedSlot: KeyedPairingSlot?
    #endif

    init(pairing: StoredPairing? = nil) {
        self.pairing = pairing
        #if SOLSTONE_SPL2
        let backing = InMemoryKeyedBacking()
        let slot = KeyedPairingSlot(backing: backing)
        self.keyedBacking = backing
        self.keyedSlot = slot
        if let pairing, !pairing.isKeyed {
            try? slot.saveLegacy(pairing)
        }
        #endif
    }

    #if SOLSTONE_SPL2
    init(keyedBacking: InMemoryKeyedBacking, keyedSlot: KeyedPairingSlot? = nil) {
        self.pairing = nil
        self.keyedBacking = keyedBacking
        self.keyedSlot = keyedSlot ?? KeyedPairingSlot(backing: keyedBacking)
    }
    #endif

    func load() throws -> StoredPairing? {
        #if SOLSTONE_SPL2
        if let slot = keyedSlot {
            switch try slot.loadUnified() {
            case .vacant:
                return lock.withLock { pairing = nil; return nil }
            case .legacy(let decoded):
                return lock.withLock { pairing ?? decoded }
            case .keyed(_, let projection):
                return lock.withLock { pairing = nil; return projection }
            }
        }
        #endif
        return lock.withLock { pairing }
    }

    func save(_ pairing: StoredPairing) throws {
        #if SOLSTONE_SPL2
        if let slot = keyedSlot {
            try slot.saveLegacy(pairing)
        }
        #endif
        lock.withLock { self.pairing = pairing }
    }

    func delete() throws {
        #if SOLSTONE_SPL2
        if let slot = keyedSlot {
            try slot.deleteSerialized()
        }
        #endif
        lock.withLock { pairing = nil }
    }

    func loadCarriedPairingRecord() throws -> CarriedPairingRecord {
        lock.withLock { record }
    }

    func saveCarriedPairingRecord(_ record: CarriedPairingRecord) throws {
        lock.withLock { self.record = record }
    }
}

public final class PairingCredentialStore: @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private let store: any PairingStoring
    private let webOriginStore: JournalWebOriginStore?
    private let onOriginPendingDrain: (@Sendable () -> Void)?
    private var storedPairingGeneration: UInt64 = 1
    private var storedAccessGeneration: UInt64 = 1
    private var hasLoadedPairingCache = false
    private var cachedPairing: StoredPairing?
    private enum CachedSelfClientID {
        case uncomputed
        case computed(String?)
    }
    private var cachedSelfClientIDState: CachedSelfClientID = .uncomputed
    private var cachedWebOriginDataStore: (revision: PairingCredentialRevision, id: UUID)?
    private var lastIdentityToken: String?
    private var lastCredentialRevision: PairingCredentialRevision?
    private var migrationRecordCache: CarriedPairingRecord?

    private func clearDerivedCachesLocked() {
        cachedSelfClientIDState = .uncomputed
        cachedWebOriginDataStore = nil
    }

    public static func selfClientID(from pairing: StoredPairing?) -> String? {
        guard let pairing,
              let cert = (try? CertChain.certificates(fromPEM: pairing.clientCertPEM))?.first
        else {
            return nil
        }
        return "sha256:" + CertChain.sha256Fingerprint(of: cert)
    }
    #if DEBUG || SOLSTONE_TEST_SUPPORT
    internal final class _IdentityTokenCounterForTesting: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func increment() { lock.withLock { value += 1 } }
    }
    @TaskLocal internal static var _identityTokenCounterForTesting: _IdentityTokenCounterForTesting?
    #endif
    #if SOLSTONE_BROWSER_INTAKE_PREVIEW
    private var browserCredentialReadable = false

    func matchesBrowserPairing(generation: UInt64, identityDigest: String) -> Bool {
        lock.withLock {
            guard browserCredentialReadable, storedPairingGeneration == generation,
                  let lastIdentityToken else { return false }
            return BrowserOpaqueString.equals(BrowserIntakeStore.identityDigest(of: lastIdentityToken), identityDigest)
        }
    }

    // Serialize the before/write/after lifecycle, including reloads and hook
    // installation. Acquire this before the credential lock in every caller
    // that reloads, matching load/save/delete.
    // Hooks must not call an identity operation on this store recursively.
    private let browserIdentityLock = NSRecursiveLock()
    private var browserMutationLock: NSLock?
    private var beforeIdentityMutation: (@Sendable (String?) throws -> Void)?
    private var afterIdentityMutation: (@Sendable (String?) -> Void)?
    private var afterCredentialLoad: (@Sendable (String?) -> Void)?

    func installBrowserHooks(
        mutationLock: NSLock? = nil,
        beforeMutation: @escaping @Sendable (String?) throws -> Void,
        afterMutation: @escaping @Sendable (String?) -> Void,
        afterLoad: @escaping @Sendable (String?) -> Void
    ) {
        browserIdentityLock.lock()
        defer { browserIdentityLock.unlock() }
        browserMutationLock = mutationLock
        beforeIdentityMutation = beforeMutation
        afterIdentityMutation = afterMutation
        afterCredentialLoad = afterLoad
        let identity = lock.withLock { browserCredentialReadable ? lastIdentityToken : nil }
        afterLoad(identity)
    }
    #endif

    public init(store: any PairingStoring) {
        self.store = store
        self.webOriginStore = nil
        self.onOriginPendingDrain = nil
    }

    internal init(
        store: any PairingStoring,
        webOriginStore: JournalWebOriginStore?,
        onOriginPendingDrain: (@Sendable () -> Void)? = nil
    ) {
        self.store = store
        self.webOriginStore = webOriginStore
        self.onOriginPendingDrain = onOriginPendingDrain
    }

    /// Defers any pending WebView-origin drain notification until the outermost
    /// entry point has released `lock`, `browserMutationLock`, and `browserIdentityLock`.
    private func withPendingOriginDrain<T>(_ body: (inout Bool) throws -> T) rethrows -> T {
        var shouldDrain = false
        defer {
            if shouldDrain {
                onOriginPendingDrain?()
            }
        }
        return try body(&shouldDrain)
    }

    public var pairingGeneration: UInt64 { lock.withLock { storedPairingGeneration } }
    public var accessMutationGeneration: UInt64 { lock.withLock { storedAccessGeneration } }

    #if SOLSTONE_SPL2
    var keyedSlot: KeyedPairingSlot? { store.keyedSlot }
    #endif

    public func matches(pairing: UInt64, access: UInt64) -> Bool {
        lock.withLock { storedPairingGeneration == pairing && storedAccessGeneration == access }
    }

    /// Serialize only the last local rename with credential replacement.
    func commitDiscoveredImport(generation: UInt64, binding: String, move: () -> Bool) -> Bool {
        lock.withLock {
            guard generation == storedPairingGeneration, let pairing = cachedPairing,
                  credentialRevisionLocked(for: pairing).revision == binding,
                  admission(for: pairing) == .ready else { return false }
            return move()
        }
    }

    private func credentialRevisionLocked(for pairing: StoredPairing) -> PairingCredentialRevision {
        if cachedPairing == pairing, let lastCredentialRevision {
            return lastCredentialRevision
        }
        if cachedPairing == pairing, let lastIdentityToken {
            let rev = PairingCredentialRevision(fingerprint: pairing.fingerprint, identityToken: lastIdentityToken)
            lastCredentialRevision = rev
            return rev
        }
        return PairingCredentialRevision(from: pairing)
    }

    public func currentPairing() -> StoredPairing? {
        lock.withLock { cachedPairing }
    }

    public func currentGenerations() -> (pairingGeneration: UInt64, accessMutationGeneration: UInt64) {
        lock.withLock { (storedPairingGeneration, storedAccessGeneration) }
    }

    private func project(
        _ record: CarriedPairingRecord,
        pairing: StoredPairing?,
        revision precomputedRevision: PairingCredentialRevision? = nil
    ) -> CarriedPairingRecord {
        guard let pairing else { return record }
        let revision = precomputedRevision ?? credentialRevisionLocked(for: pairing)
        guard record.freshPairIntent == revision else { return record }
        if record.freshPairObligation == revision {
            var committed = record
            committed.freshPairIntent = nil
            return committed
        }
        var committed = CarriedPairingRecord()
        committed.freshPairObligation = revision
        return committed
    }

    func carriedPairingRecord() throws -> CarriedPairingRecord {
        lock.lock()
        defer { lock.unlock() }
        if let migrationRecordCache { return migrationRecordCache }
        let rawPairing = try store.load()
        let record = try store.loadCarriedPairingRecord()
        let projected = project(record, pairing: rawPairing)
        migrationRecordCache = projected
        return projected
    }

    func saveCarriedPairingRecord(_ record: CarriedPairingRecord) throws {
        lock.lock()
        defer { lock.unlock() }
        do {
            try store.saveCarriedPairingRecord(record)
            let pairing = cachedPairing ?? (try? store.load())
            migrationRecordCache = project(record, pairing: pairing)
            cachedWebOriginDataStore = nil
        } catch {
            migrationRecordCache = nil
            cachedWebOriginDataStore = nil
            throw error
        }
    }

    func saveCarriedPairingRecord(
        _ record: CarriedPairingRecord,
        expected: CarriedPairingRecord,
        whilePairing expectedPairing: PairingCredentialRevision
    ) throws {
        try withPendingOriginDrain { shouldDrain in
            #if SOLSTONE_BROWSER_INTAKE_PREVIEW
            browserIdentityLock.lock()
            defer { browserIdentityLock.unlock() }
            #endif
            lock.lock()
            defer { lock.unlock() }
            guard let pairing = try loadLocked(shouldDrain: &shouldDrain),
                  PairingCredentialRevision(from: pairing) == expectedPairing else {
                throw PairingCredentialStoreError.staleGeneration
            }
            let durableRecord = try store.loadCarriedPairingRecord()
            let projectedDurable = project(durableRecord, pairing: pairing)
            migrationRecordCache = projectedDurable
            guard projectedDurable == expected else { throw PairingCredentialStoreError.staleGeneration }
            try store.saveCarriedPairingRecord(record)
            migrationRecordCache = project(record, pairing: pairing)
            cachedWebOriginDataStore = nil
        }
    }

    private func isAdmittedLocked(pairing: StoredPairing?, record: CarriedPairingRecord) -> CarriedPairingAdmission {
        #if SOLSTONE_SPL2
        if let keyed = pairing?.keyed {
            guard keyed.phase != .unconfirmed else { return .blocked }
            guard record.invalidation == nil else { return .blocked }
            if let slot = store.keyedSlot,
               slot.isFenced(keyed.revision) || slot.isHandleFenced(keyed.handle) {
                return .blocked
            }
            return .ready
        }
        #endif
        guard record.invalidation == nil else { return .blocked }
        return pairing == nil ? .absent : .ready
    }

    /// Ordinary traffic is admitted only for a stored credential with no durable
    /// invalidation in progress.
    func admission(for pairing: StoredPairing?) -> CarriedPairingAdmission {
        lock.lock()
        defer { lock.unlock() }
        guard let record = try? carriedPairingRecord() else { return .blocked }
        return isAdmittedLocked(pairing: pairing, record: record)
    }

    func currentAdmittedRevision(matching identity: TunnelPairingIdentity) -> PairingCredentialRevision? {
        withPendingOriginDrain { shouldDrain in
            #if SOLSTONE_BROWSER_INTAKE_PREVIEW
            browserIdentityLock.lock()
            defer { browserIdentityLock.unlock() }
            #endif
            lock.lock()
            defer { lock.unlock() }
            guard let pairing = try? loadLocked(shouldDrain: &shouldDrain),
                  pairing.instanceID == identity.instanceID,
                  pairing.fingerprint == identity.fingerprint,
                  admission(for: pairing) == .ready else { return nil }
            return credentialRevisionLocked(for: pairing)
        }
    }

    /// Reads admission from the in-memory credential and migration-record cache
    /// for display and status paths without touching Keychain on steady-state reads.
    /// Falls through to a single durable load (after releasing `lock` to preserve
    /// lock order) when the cache is cold or invalidated.
    func cachedAdmittedRevision(matching identity: TunnelPairingIdentity) -> PairingCredentialRevision? {
        enum CacheLookup {
            case hit(PairingCredentialRevision?)
            case miss
        }
        let lookup: CacheLookup = lock.withLock {
            guard let pairing = cachedPairing, let record = migrationRecordCache else { return .miss }
            guard pairing.instanceID == identity.instanceID,
                  pairing.fingerprint == identity.fingerprint,
                  isAdmittedLocked(pairing: pairing, record: record) == .ready else {
                return .hit(nil)
            }
            #if SOLSTONE_SPL2
            if let keyed = pairing.keyed, let slot = store.keyedSlot {
                if slot.cachedKeyedSnapshot()?.revision != keyed.revision {
                    return .miss
                }
            }
            #endif
            return .hit(credentialRevisionLocked(for: pairing))
        }
        switch lookup {
        case .hit(let revision):
            return revision
        case .miss:
            return currentAdmittedRevision(matching: identity)
        }
    }

    func cachedAdmissionIsReady(matching identity: TunnelPairingIdentity) -> Bool {
        cachedAdmittedRevision(matching: identity) != nil
    }

    #if SOLSTONE_SPL2
    private func keyedSlotMatchesLocked(_ pairing: StoredPairing?) -> Bool {
        guard let slot = store.keyedSlot else { return true }
        let snapshot = slot.cachedKeyedSnapshot()
        if let keyed = pairing?.keyed {
            return snapshot?.revision == keyed.revision
        }
        if pairing == nil {
            return snapshot == nil
        }
        return true
    }
    #endif

    /// Returns the cached pairing without touching Keychain in steady state (including
    /// when unpaired once loaded). Falls through to a single durable `load()` when cold,
    /// releasing `lock` first to preserve lock order with `browserIdentityLock`.
    func cachedPairingOrLoad() -> StoredPairing? {
        enum Lookup {
            case hit(StoredPairing?)
            case miss
        }
        let lookup: Lookup = lock.withLock {
            guard hasLoadedPairingCache else { return .miss }
            #if SOLSTONE_SPL2
            guard keyedSlotMatchesLocked(cachedPairing) else { return .miss }
            #endif
            return .hit(cachedPairing)
        }
        switch lookup {
        case .hit(let pairing):
            return pairing
        case .miss:
            return try? load()
        }
    }

    /// Steady-state check for whether a durable pairing is currently stored (0 Keychain XPC
    /// in both paired and unpaired steady state after first load).
    func cachedHasDurablePairing() -> Bool {
        cachedPairingOrLoad() != nil
    }

    /// Steady-state SHA-256 client identity derived from the stored client certificate.
    /// Caches both valid fingerprints and absent/malformed PEM (`nil`) until the cached
    /// pairing changes.
    func cachedSelfClientID() -> String? {
        enum Lookup {
            case hit(String?)
            case miss
        }
        let lookup: Lookup = lock.withLock {
            guard hasLoadedPairingCache else { return .miss }
            #if SOLSTONE_SPL2
            guard keyedSlotMatchesLocked(cachedPairing) else { return .miss }
            #endif
            switch cachedSelfClientIDState {
            case .computed(let value):
                return .hit(value)
            case .uncomputed:
                let computed = Self.selfClientID(from: cachedPairing)
                cachedSelfClientIDState = .computed(computed)
                return .hit(computed)
            }
        }
        switch lookup {
        case .hit(let value):
            return value
        case .miss:
            _ = try? load()
            return lock.withLock {
                guard hasLoadedPairingCache else { return nil }
                if case .computed(let value) = cachedSelfClientIDState {
                    return value
                }
                let computed = Self.selfClientID(from: cachedPairing)
                cachedSelfClientIDState = .computed(computed)
                return computed
            }
        }
    }

    /// Steady-state cached WebView data-store UUID lookup for SwiftUI display paths.
    /// Fast-paths `pairing == current` using `credentialRevisionLocked(for:)` with 0
    /// `identityToken`/PEM/SHA-256 work, and falls through to `webOriginDataStoreID(for:)`
    /// once when cold or invalidated.
    func cachedWebOriginDataStoreID(for pairing: StoredPairing) -> UUID? {
        guard webOriginStore != nil else { return nil }
        enum Lookup {
            case hit(UUID?)
            case miss
        }
        let lookup: Lookup = lock.withLock {
            guard hasLoadedPairingCache, let current = cachedPairing, let record = migrationRecordCache else {
                return .miss
            }
            #if SOLSTONE_SPL2
            guard keyedSlotMatchesLocked(current) else { return .miss }
            #endif
            let rev = credentialRevisionLocked(for: current)
            let matchesCurrent = (pairing == current) || (PairingCredentialRevision(from: pairing) == rev)
            guard matchesCurrent,
                  isAdmittedLocked(pairing: current, record: record) == .ready else {
                return .hit(nil)
            }
            if let cached = cachedWebOriginDataStore, cached.revision == rev {
                return .hit(cached.id)
            }
            return .miss
        }
        switch lookup {
        case .hit(let id):
            return id
        case .miss:
            let resolved = webOriginDataStoreID(for: pairing)
            if let resolved {
                lock.withLock {
                    guard hasLoadedPairingCache,
                          let current = cachedPairing,
                          let record = migrationRecordCache,
                          isAdmittedLocked(pairing: current, record: record) == .ready else { return }
                    let rev = credentialRevisionLocked(for: current)
                    let matchesCurrent = (pairing == current) || (PairingCredentialRevision(from: pairing) == rev)
                    guard matchesCurrent else { return }
                    cachedWebOriginDataStore = (revision: rev, id: resolved)
                }
            }
            return resolved
        }
    }

    #if SOLSTONE_SPL2
    /// Reads the carried-pairing invalidation flag without decoding the pairing
    /// credential itself (used when a keyed item is fenced after a failed delete).
    func hasOpenDurableInvalidation() -> Bool {
        lock.withLock {
            if let migrationRecordCache { return migrationRecordCache.invalidation != nil }
            return (try? store.loadCarriedPairingRecord().invalidation) != nil
        }
    }

    /// Updates the in-memory cached projection in place when it refers to the
    /// same keyed handle (0 I/O, no generation bump).
    func refreshCachedKeyedProjection(_ projection: StoredPairing) {
        guard let handle = projection.keyed?.handle else { return }
        lock.withLock {
            if cachedPairing?.keyed?.handle == handle {
                hasLoadedPairingCache = true
                cachedPairing = projection
                clearDerivedCachesLocked()
            }
        }
    }
    #endif

    func ordinarySyncRevision(for identity: TunnelPairingIdentity?) -> String? {
        guard let identity else { return nil }
        return currentAdmittedRevision(matching: identity)?.revision
    }

    func ordinarySyncIsCurrent(_ context: JournalUploadContext) -> Bool {
        withPendingOriginDrain { shouldDrain in
            #if SOLSTONE_BROWSER_INTAKE_PREVIEW
            browserIdentityLock.lock()
            defer { browserIdentityLock.unlock() }
            #endif
            lock.lock()
            defer { lock.unlock() }
            guard let expectedRevision = context.credentialRevision,
                  let pairing = try? loadLocked(shouldDrain: &shouldDrain),
                  pairing.instanceID == context.pairing.instanceID,
                  pairing.fingerprint == context.pairing.fingerprint,
                  credentialRevisionLocked(for: pairing).revision == expectedRevision,
                  admission(for: pairing) == .ready else { return false }
            return true
        }
    }

    func markAnswerIsCurrent(_ expectedRevision: PairingCredentialRevision) -> Bool {
        withPendingOriginDrain { shouldDrain in
            #if SOLSTONE_BROWSER_INTAKE_PREVIEW
            browserIdentityLock.lock()
            defer { browserIdentityLock.unlock() }
            #endif
            lock.lock()
            defer { lock.unlock() }
            guard let pairing = try? loadLocked(shouldDrain: &shouldDrain),
                  credentialRevisionLocked(for: pairing) == expectedRevision,
                  admission(for: pairing) == .ready else { return false }
            return true
        }
    }

    /// Reads the remembered loopback port for `pairing` only while it remains
    /// the stored, ready credential at `expectedGeneration`.
    func preferredWebOriginPort(for pairing: StoredPairing, expectedGeneration: UInt64) -> UInt16? {
        guard let webOriginStore else { return nil }
        return withPendingOriginDrain { shouldDrain in
            #if SOLSTONE_BROWSER_INTAKE_PREVIEW
            browserIdentityLock.lock()
            defer { browserIdentityLock.unlock() }
            #endif
            lock.lock()
            defer { lock.unlock() }
            guard let current = try? loadLocked(shouldDrain: &shouldDrain),
                  storedPairingGeneration == expectedGeneration,
                  PairingCredentialRevision(from: current) == PairingCredentialRevision(from: pairing),
                  admission(for: current) == .ready else {
                return nil
            }
            return webOriginStore.preferredPort(for: current)
        }
    }

    /// Atomically persists a bound non-zero loopback port under the credential
    /// lock so a late connect racing unpair, switch, or invalidation cannot
    /// resurrect a retired origin record.
    @discardableResult
    func recordWebOriginPort(_ port: UInt16, for pairing: StoredPairing, expectedGeneration: UInt64) -> Bool {
        guard port != 0, let webOriginStore else { return false }
        return withPendingOriginDrain { shouldDrain in
            #if SOLSTONE_BROWSER_INTAKE_PREVIEW
            browserIdentityLock.lock()
            defer { browserIdentityLock.unlock() }
            #endif
            lock.lock()
            defer { lock.unlock() }
            guard let current = try? loadLocked(shouldDrain: &shouldDrain),
                  storedPairingGeneration == expectedGeneration,
                  PairingCredentialRevision(from: current) == PairingCredentialRevision(from: pairing),
                  admission(for: current) == .ready else {
                return false
            }
            if webOriginStore.recordPort(port, for: current) != nil {
                shouldDrain = true
            }
            return true
        }
    }

    /// Atomically returns or allocates the persistent WebView data-store UUID
    /// for `pairing` only while it remains the stored, ready credential.
    func webOriginDataStoreID(for pairing: StoredPairing) -> UUID? {
        guard let webOriginStore else { return nil }
        return withPendingOriginDrain { shouldDrain in
            #if SOLSTONE_BROWSER_INTAKE_PREVIEW
            browserIdentityLock.lock()
            defer { browserIdentityLock.unlock() }
            #endif
            lock.lock()
            defer { lock.unlock() }
            guard let current = try? loadLocked(shouldDrain: &shouldDrain),
                  PairingCredentialRevision(from: current) == PairingCredentialRevision(from: pairing),
                  admission(for: current) == .ready else {
                return nil
            }
            let allocation = webOriginStore.dataStoreID(for: current)
            if allocation.replaced != nil {
                shouldDrain = true
            }
            return allocation.id
        }
    }

    /// Linearizes a synchronous custody write/removal against durable invalidation.
    /// The operation must not call back into this store or suspend.
    func withOrdinarySyncAdmission<T>(
        _ context: JournalUploadContext,
        operation: () throws -> T
    ) throws -> T? {
        try withPendingOriginDrain { shouldDrain in
            #if SOLSTONE_BROWSER_INTAKE_PREVIEW
            browserIdentityLock.lock()
            defer { browserIdentityLock.unlock() }
            #endif
            lock.lock()
            defer { lock.unlock() }
            guard let expectedRevision = context.credentialRevision,
                  let pairing = try? loadLocked(shouldDrain: &shouldDrain),
                  pairing.instanceID == context.pairing.instanceID,
                  pairing.fingerprint == context.pairing.fingerprint,
                  credentialRevisionLocked(for: pairing).revision == expectedRevision,
                  admission(for: pairing) == .ready else { return nil }
            return try operation()
        }
    }

#if SOLSTONE_BROWSER_INTAKE_PREVIEW
    /// Linearizes browser custody release against durable invalidation. The
    /// route generation and identity digest bind the commit to the connection
    /// that obtained the listing; the operation must be synchronous.
    func withOrdinaryBrowserAdmission<T>(
        generation: UInt64,
        identityDigest: String,
        operation: () throws -> T
    ) throws -> T? {
        lock.lock()
        defer { lock.unlock() }
        guard browserCredentialReadable,
              storedPairingGeneration == generation,
              let identity = lastIdentityToken,
              BrowserOpaqueString.equals(BrowserIntakeStore.identityDigest(of: identity), identityDigest),
              let pairing = cachedPairing,
              admission(for: pairing) == .ready else { return nil }
        return try operation()
    }
#endif

    func owns(_ fingerprint: PairingCredentialRevision, operationID: String) -> Bool {
        withPendingOriginDrain { shouldDrain in
            #if SOLSTONE_BROWSER_INTAKE_PREVIEW
            browserIdentityLock.lock()
            defer { browserIdentityLock.unlock() }
            #endif
            lock.lock()
            defer { lock.unlock() }
            guard let pairing = try? loadLocked(shouldDrain: &shouldDrain),
                  let record = try? carriedPairingRecord() else { return false }
            let current = credentialRevisionLocked(for: pairing)
            guard current == fingerprint else { return false }
            guard let invalidation = record.invalidation else { return false }
            return invalidation.operationID == operationID
                && invalidation.fingerprint == fingerprint.fingerprint
                && invalidation.revision == fingerprint.revision
        }
    }

    func beginInvalidation(for pairing: StoredPairing, operationID: String = UUID().uuidString) throws -> CarriedPairingInvalidation {
        try withPendingOriginDrain { shouldDrain in
            #if SOLSTONE_BROWSER_INTAKE_PREVIEW
            browserIdentityLock.lock()
            defer { browserIdentityLock.unlock() }
            #endif
            lock.lock()
            defer { lock.unlock() }
            let identity = PairingCredentialRevision(from: pairing)
            guard let current = try loadLocked(shouldDrain: &shouldDrain),
                  PairingCredentialRevision(from: current) == identity else {
                throw PairingCredentialStoreError.staleGeneration
            }
            var record = try carriedPairingRecord()
            if let existing = record.invalidation {
                guard existing.fingerprint == identity.fingerprint,
                      existing.revision == identity.revision,
                      existing.journalIdentity == journalMarkConfirmationIdentity(for: pairing) else {
                    throw PairingCredentialStoreError.staleGeneration
                }
                cachedWebOriginDataStore = nil
                if webOriginStore?.forget() != nil {
                    shouldDrain = true
                }
                return existing
            }
            let invalidation = CarriedPairingInvalidation(
                operationID: operationID,
                fingerprint: identity.fingerprint,
                journalIdentity: journalMarkConfirmationIdentity(for: pairing),
                revision: identity.revision,
                remoteRetirementAttempted: false,
                remoteRetirementConfirmed: false,
                credentialCleanupPending: true
            )
            record.invalidation = invalidation
            try saveCarriedPairingRecord(record)
            cachedWebOriginDataStore = nil
            if webOriginStore?.forget() != nil {
                shouldDrain = true
            }
            return invalidation
        }
    }

    func updateInvalidation(_ invalidation: CarriedPairingInvalidation) throws {
        lock.lock()
        defer { lock.unlock() }
        var record = try carriedPairingRecord()
        guard record.invalidation?.operationID == invalidation.operationID,
              record.invalidation?.fingerprint == invalidation.fingerprint,
              record.invalidation?.revision == invalidation.revision,
              record.invalidation?.journalIdentity == invalidation.journalIdentity else {
            throw PairingCredentialStoreError.staleGeneration
        }
        record.invalidation = invalidation
        try saveCarriedPairingRecord(record)
    }

    func updateInvalidation(
        _ invalidation: CarriedPairingInvalidation,
        whilePairing pairing: StoredPairing
    ) throws {
        try withPendingOriginDrain { shouldDrain in
            #if SOLSTONE_BROWSER_INTAKE_PREVIEW
            browserIdentityLock.lock()
            defer { browserIdentityLock.unlock() }
            #endif
            lock.lock()
            defer { lock.unlock() }
            guard let current = try loadLocked(shouldDrain: &shouldDrain),
                  PairingCredentialRevision(from: current) == PairingCredentialRevision(from: pairing) else {
                throw PairingCredentialStoreError.staleGeneration
            }
            var record = try carriedPairingRecord()
            guard record.invalidation?.operationID == invalidation.operationID,
                  record.invalidation?.fingerprint == invalidation.fingerprint,
                  record.invalidation?.revision == invalidation.revision,
                  record.invalidation?.journalIdentity == invalidation.journalIdentity else {
                throw PairingCredentialStoreError.staleGeneration
            }
            record.invalidation = invalidation
            try saveCarriedPairingRecord(record)
        }
    }

    func clearInvalidation(
        operationID: String,
        fingerprint: String,
        revision: String,
        expectedCurrentPairing: PairingCredentialRevision?
    ) throws {
        try withPendingOriginDrain { shouldDrain in
            #if SOLSTONE_BROWSER_INTAKE_PREVIEW
            browserIdentityLock.lock()
            defer { browserIdentityLock.unlock() }
            #endif
            lock.lock()
            defer { lock.unlock() }
            let current = try loadLocked(shouldDrain: &shouldDrain)
            let currentRevision = current.map { PairingCredentialRevision(from: $0) }
            guard currentRevision == expectedCurrentPairing else {
                throw PairingCredentialStoreError.staleGeneration
            }
            var record = try carriedPairingRecord()
            guard record.invalidation?.operationID == operationID,
                  record.invalidation?.fingerprint == fingerprint,
                  record.invalidation?.revision == revision else {
                throw PairingCredentialStoreError.staleGeneration
            }
            record.invalidation = nil
            if record.decision?.credentialFingerprint == fingerprint,
               record.decision?.credentialRevision == revision {
                record.decision = nil
            }
            try saveCarriedPairingRecord(record)
        }
    }

    public func load() throws -> StoredPairing? {
        try withPendingOriginDrain { shouldDrain in
            #if SOLSTONE_BROWSER_INTAKE_PREVIEW
            browserIdentityLock.lock()
            defer { browserIdentityLock.unlock() }
            #endif
            return try loadLocked(shouldDrain: &shouldDrain)
        }
    }

    private func loadLocked(shouldDrain: inout Bool) throws -> StoredPairing? {
        lock.lock()
        let loaded: StoredPairing?
        let durableMigrationRecord: CarriedPairingRecord
        do {
            loaded = try store.load()
            durableMigrationRecord = try store.loadCarriedPairingRecord()
        } catch {
            migrationRecordCache = nil
            #if SOLSTONE_BROWSER_INTAKE_PREVIEW
            browserCredentialReadable = false
            let hook = afterCredentialLoad
            lock.unlock()
            hook?(nil)
            #else
            lock.unlock()
            #endif
            throw error
        }
        let previous = cachedPairing
        let wasLoaded = hasLoadedPairingCache
        hasLoadedPairingCache = true
        cachedPairing = loaded
        if !wasLoaded || loaded != previous {
            clearDerivedCachesLocked()
        }
        // Refresh the device record with the credential so callers never
        // evaluate admission for the returned pairing against a stale cache.
        let identity: String?
        let revision: PairingCredentialRevision?
        if let loaded {
            if loaded == previous, let existingToken = lastIdentityToken {
                identity = existingToken
                revision = lastCredentialRevision ?? PairingCredentialRevision(fingerprint: loaded.fingerprint, identityToken: existingToken)
            } else {
                let computedToken = Self.identityToken(for: loaded)
                identity = computedToken
                revision = PairingCredentialRevision(fingerprint: loaded.fingerprint, identityToken: computedToken)
            }
        } else {
            identity = nil
            revision = nil
        }
        let projected = project(durableMigrationRecord, pairing: loaded, revision: revision)
        migrationRecordCache = projected
        if identity.map({ Data($0.utf8) }) != lastIdentityToken.map({ Data($0.utf8) }) {
            lastIdentityToken = identity
            storedPairingGeneration &+= 1
            storedAccessGeneration &+= 1
        } else if loaded != previous {
            #if SOLSTONE_SPL2
            let sameKeyedHandle = loaded?.keyed != nil
                && previous?.keyed != nil
                && loaded?.keyed?.handle == previous?.keyed?.handle
            if !sameKeyedHandle {
                storedAccessGeneration &+= 1
            }
            #else
            storedAccessGeneration &+= 1
            #endif
        }
        lastCredentialRevision = revision
        if let webOriginStore {
            if let revision, projected.invalidation == nil {
                if webOriginStore.reconcile(activePairingKey: revision.revision) != nil {
                    cachedWebOriginDataStore = nil
                    shouldDrain = true
                }
            } else {
                cachedWebOriginDataStore = nil
                if webOriginStore.forget() != nil {
                    shouldDrain = true
                }
            }
        } else if projected.invalidation != nil {
            cachedWebOriginDataStore = nil
        }
        #if SOLSTONE_BROWSER_INTAKE_PREVIEW
        browserCredentialReadable = true
        let hook = afterCredentialLoad
        lock.unlock()
        hook?(identity)
        #else
        lock.unlock()
        #endif
        return loaded
    }

    public func save(_ pairing: StoredPairing, expectedGeneration: UInt64? = nil) throws {
        try withPendingOriginDrain { shouldDrain in
            #if SOLSTONE_BROWSER_INTAKE_PREVIEW
            browserIdentityLock.lock()
            defer { browserIdentityLock.unlock() }
            #endif
            try saveLocked(pairing, expectedGeneration: expectedGeneration, shouldDrain: &shouldDrain)
        }
    }

    private func saveLocked(
        _ pairing: StoredPairing,
        expectedGeneration: UInt64? = nil,
        shouldDrain: inout Bool
    ) throws {
        #if SOLSTONE_BROWSER_INTAKE_PREVIEW
        browserMutationLock?.lock()
        defer { browserMutationLock?.unlock() }
        #endif
        let token = Self.identityToken(for: pairing)
        lock.lock()
        var holdsLock = true
        defer {
            if holdsLock { lock.unlock() }
        }
        if let expectedGeneration, expectedGeneration != storedPairingGeneration {
            holdsLock = false
            lock.unlock()
            throw PairingCredentialStoreError.staleGeneration
        }
        #if SOLSTONE_BROWSER_INTAKE_PREVIEW
        let wasBrowserCredentialReadable = browserCredentialReadable
        browserCredentialReadable = false
        let hook = beforeIdentityMutation
        if let hook {
            holdsLock = false
            lock.unlock()
            do { try hook(token) }
            catch {
                lock.withLock { browserCredentialReadable = wasBrowserCredentialReadable }
                throw error
            }
            lock.lock()
            holdsLock = true
            if let expectedGeneration, expectedGeneration != storedPairingGeneration {
                holdsLock = false
                lock.unlock()
                throw PairingCredentialStoreError.staleGeneration
            }
        }
        #endif
        do {
            try store.save(pairing)
        } catch {
            #if SOLSTONE_BROWSER_INTAKE_PREVIEW
            browserCredentialReadable = wasBrowserCredentialReadable
            let afterHook = afterIdentityMutation
            let previousIdentity = lastIdentityToken
            holdsLock = false
            lock.unlock()
            afterHook?(previousIdentity)
            #endif
            throw error
        }
        hasLoadedPairingCache = true
        cachedPairing = pairing
        clearDerivedCachesLocked()
        migrationRecordCache = nil
        lastIdentityToken = token
        lastCredentialRevision = PairingCredentialRevision(fingerprint: pairing.fingerprint, identityToken: token)
        storedPairingGeneration &+= 1
        storedAccessGeneration &+= 1
        if webOriginStore?.forget() != nil {
            shouldDrain = true
        }
        #if SOLSTONE_BROWSER_INTAKE_PREVIEW
        browserCredentialReadable = true
        let afterHook = afterIdentityMutation
        #endif
        holdsLock = false
        lock.unlock()
        #if SOLSTONE_BROWSER_INTAKE_PREVIEW
        afterHook?(token)
        #endif
    }

    func saveFreshPair(_ pairing: StoredPairing) throws {
        try saveFreshPair(pairing, expectingAbsentGeneration: nil)
    }

    func saveFreshPairIfAbsent(_ pairing: StoredPairing, expectedGeneration: UInt64) throws {
        try saveFreshPair(pairing, expectingAbsentGeneration: expectedGeneration)
    }

    private func saveFreshPair(_ pairing: StoredPairing, expectingAbsentGeneration: UInt64?) throws {
        try withPendingOriginDrain { shouldDrain in
            #if SOLSTONE_BROWSER_INTAKE_PREVIEW
            browserIdentityLock.lock()
            defer { browserIdentityLock.unlock() }
            #endif
            lock.lock()
            defer { lock.unlock() }
            if let expected = expectingAbsentGeneration {
                guard try loadLocked(shouldDrain: &shouldDrain) == nil,
                      storedPairingGeneration == expected,
                      try carriedPairingRecord().invalidation == nil else {
                    throw PairingCredentialStoreError.staleGeneration
                }
            }
            var rawRecord = try store.loadCarriedPairingRecord()
            rawRecord.freshPairIntent = PairingCredentialRevision(from: pairing)
            try store.saveCarriedPairingRecord(rawRecord)
            do {
                try saveLocked(pairing, expectedGeneration: expectingAbsentGeneration, shouldDrain: &shouldDrain)
            } catch {
                migrationRecordCache = nil
                throw error
            }
        }
    }

    func saveFreshPair(_ pairing: StoredPairing, after invalidation: CarriedPairingInvalidation) throws {
        try withPendingOriginDrain { shouldDrain in
            #if SOLSTONE_BROWSER_INTAKE_PREVIEW
            browserIdentityLock.lock()
            defer { browserIdentityLock.unlock() }
            #endif
            lock.lock()
            defer { lock.unlock() }
            guard let current = try loadLocked(shouldDrain: &shouldDrain),
                  PairingCredentialRevision(from: current).fingerprint == invalidation.fingerprint,
                  PairingCredentialRevision(from: current).revision == invalidation.revision,
                  let record = try? carriedPairingRecord(),
                  record.invalidation?.operationID == invalidation.operationID,
                  record.invalidation?.fingerprint == invalidation.fingerprint,
                  record.invalidation?.revision == invalidation.revision,
                  record.invalidation?.journalIdentity == invalidation.journalIdentity,
                  record.invalidation?.remoteRetirementAttempted == true else {
                throw PairingCredentialStoreError.staleGeneration
            }
            var rawRecord = try store.loadCarriedPairingRecord()
            rawRecord.freshPairIntent = PairingCredentialRevision(from: pairing)
            try store.saveCarriedPairingRecord(rawRecord)
            do {
                try saveLocked(pairing, shouldDrain: &shouldDrain)
            } catch {
                migrationRecordCache = nil
                throw error
            }
        }
    }

    func save(_ pairing: StoredPairing, after invalidation: CarriedPairingInvalidation) throws {
        try withPendingOriginDrain { shouldDrain in
            #if SOLSTONE_BROWSER_INTAKE_PREVIEW
            browserIdentityLock.lock()
            defer { browserIdentityLock.unlock() }
            #endif
            lock.lock()
            defer { lock.unlock() }
            guard let current = try loadLocked(shouldDrain: &shouldDrain),
                  PairingCredentialRevision(from: current).fingerprint == invalidation.fingerprint,
                  PairingCredentialRevision(from: current).revision == invalidation.revision,
                  let record = try? carriedPairingRecord(),
                  record.invalidation?.operationID == invalidation.operationID,
                  record.invalidation?.fingerprint == invalidation.fingerprint,
                  record.invalidation?.revision == invalidation.revision,
                  record.invalidation?.journalIdentity == invalidation.journalIdentity,
                  record.invalidation?.remoteRetirementAttempted == true else {
                throw PairingCredentialStoreError.staleGeneration
            }
            try saveLocked(pairing, shouldDrain: &shouldDrain)
        }
    }

    func delete(after invalidation: CarriedPairingInvalidation) throws {
        try withPendingOriginDrain { shouldDrain in
            #if SOLSTONE_BROWSER_INTAKE_PREVIEW
            browserIdentityLock.lock()
            defer { browserIdentityLock.unlock() }
            #endif
            lock.lock()
            defer { lock.unlock() }
            guard let current = try loadLocked(shouldDrain: &shouldDrain),
                  PairingCredentialRevision(from: current).fingerprint == invalidation.fingerprint,
                  PairingCredentialRevision(from: current).revision == invalidation.revision,
                  let record = try? carriedPairingRecord(),
                  record.invalidation?.operationID == invalidation.operationID,
                  record.invalidation?.fingerprint == invalidation.fingerprint,
                  record.invalidation?.revision == invalidation.revision,
                  record.invalidation?.journalIdentity == invalidation.journalIdentity,
                  record.invalidation?.remoteRetirementAttempted == true else {
                throw PairingCredentialStoreError.staleGeneration
            }
            try deleteLocked(expectedGeneration: storedPairingGeneration, shouldDrain: &shouldDrain)
            guard try store.load() == nil else { throw PairingCredentialStoreError.staleGeneration }
        }
    }

    public func delete(expectedGeneration: UInt64? = nil, expectedAccessGeneration: UInt64? = nil) throws {
        try withPendingOriginDrain { shouldDrain in
            #if SOLSTONE_BROWSER_INTAKE_PREVIEW
            browserIdentityLock.lock()
            defer { browserIdentityLock.unlock() }
            #endif
            try deleteLocked(
                expectedGeneration: expectedGeneration,
                expectedAccessGeneration: expectedAccessGeneration,
                shouldDrain: &shouldDrain
            )
        }
    }

    private func deleteLocked(
        expectedGeneration: UInt64? = nil,
        expectedAccessGeneration: UInt64? = nil,
        shouldDrain: inout Bool
    ) throws {
        #if SOLSTONE_BROWSER_INTAKE_PREVIEW
        browserMutationLock?.lock()
        defer { browserMutationLock?.unlock() }
        #endif
        lock.lock()
        var holdsLock = true
        defer {
            if holdsLock { lock.unlock() }
        }
        if let expectedGeneration, expectedGeneration != storedPairingGeneration {
            holdsLock = false
            lock.unlock()
            throw PairingCredentialStoreError.staleGeneration
        }
        if let expectedAccessGeneration, expectedAccessGeneration != storedAccessGeneration {
            holdsLock = false
            lock.unlock()
            throw PairingCredentialStoreError.staleGeneration
        }
        #if SOLSTONE_BROWSER_INTAKE_PREVIEW
        let wasBrowserCredentialReadable = browserCredentialReadable
        browserCredentialReadable = false
        let hook = beforeIdentityMutation
        if let hook {
            holdsLock = false
            lock.unlock()
            do { try hook(nil) }
            catch {
                lock.withLock { browserCredentialReadable = wasBrowserCredentialReadable }
                throw error
            }
            lock.lock()
            holdsLock = true
            if let expectedGeneration, expectedGeneration != storedPairingGeneration {
                holdsLock = false
                lock.unlock()
                throw PairingCredentialStoreError.staleGeneration
            }
            if let expectedAccessGeneration, expectedAccessGeneration != storedAccessGeneration {
                holdsLock = false
                lock.unlock()
                throw PairingCredentialStoreError.staleGeneration
            }
        }
        #endif
        do {
            #if SOLSTONE_SPL2
            if let expectedHandle = cachedPairing?.keyed?.handle, let slot = store.keyedSlot {
                try slot.removeIfPresent(expectedHandle: expectedHandle)
            } else {
                try store.delete()
                store.keyedSlot?.noteExternalDelete()
            }
            #else
            try store.delete()
            #endif
        } catch {
            #if SOLSTONE_BROWSER_INTAKE_PREVIEW
            browserCredentialReadable = wasBrowserCredentialReadable
            let afterHook = afterIdentityMutation
            let previousIdentity = lastIdentityToken
            holdsLock = false
            lock.unlock()
            afterHook?(previousIdentity)
            #endif
            throw error
        }
        hasLoadedPairingCache = true
        cachedPairing = nil
        clearDerivedCachesLocked()
        lastIdentityToken = nil
        lastCredentialRevision = nil
        storedPairingGeneration &+= 1
        storedAccessGeneration &+= 1
        if webOriginStore?.forget() != nil {
            shouldDrain = true
        }
        #if SOLSTONE_BROWSER_INTAKE_PREVIEW
        browserCredentialReadable = true
        let afterHook = afterIdentityMutation
        #endif
        holdsLock = false
        lock.unlock()
        #if SOLSTONE_BROWSER_INTAKE_PREVIEW
        afterHook?(nil)
        #endif
    }

    public func updateRelayAccess(
        expectedPairingGen: UInt64,
        expectedAccessGen: UInt64,
        relayOrigin: String,
        deviceToken: String,
        expiresAtString: String?,
        beforeSave: () throws -> Void = {}
    ) throws -> (pairing: StoredPairing, newAccessGen: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        guard expectedPairingGen == storedPairingGeneration,
              expectedAccessGen == storedAccessGeneration else {
            throw PairingCredentialStoreError.staleGeneration
        }
        guard let existing = cachedPairing ?? (try? store.load()) else {
            throw PairingCredentialStoreError.noPairingFound
        }
        #if SOLSTONE_SPL2
        if existing.isKeyed {
            throw PairingCredentialStoreError.staleGeneration
        }
        #endif

        let updated = StoredPairing(
            instanceID: existing.instanceID,
            homeLabel: existing.homeLabel,
            relayEndpoint: relayOrigin,
            fingerprint: existing.fingerprint,
            clientCertPEM: existing.clientCertPEM,
            clientKeyPEM: existing.clientKeyPEM,
            caChainPEM: existing.caChainPEM,
            relayEnrollment: .enrolled(deviceToken: deviceToken, expiresAt: expiresAtString),
            localEndpoints: existing.localEndpoints,
            pairedAt: existing.pairedAt
        )

        try beforeSave()
        try store.save(updated)
        let token = Self.identityToken(for: updated)
        hasLoadedPairingCache = true
        cachedPairing = updated
        clearDerivedCachesLocked()
        lastIdentityToken = token
        lastCredentialRevision = PairingCredentialRevision(fingerprint: updated.fingerprint, identityToken: token)
        storedAccessGeneration &+= 1
        return (pairing: updated, newAccessGen: storedAccessGeneration)
    }

    /// Saves the journal's current direct addresses on the pairing. Not an access change, so
    /// neither generation moves.
    public func replaceLocalEndpoints(
        expectedPairingGen: UInt64,
        endpoints: [LocalEndpoint]
    ) throws -> StoredPairing {
        lock.lock()
        defer { lock.unlock() }
        guard expectedPairingGen == storedPairingGeneration else {
            throw PairingCredentialStoreError.staleGeneration
        }
        guard let existing = cachedPairing ?? (try? store.load()) else {
            throw PairingCredentialStoreError.noPairingFound
        }
        #if SOLSTONE_SPL2
        if existing.isKeyed {
            throw PairingCredentialStoreError.staleGeneration
        }
        #endif

        let updated = StoredPairing(
            instanceID: existing.instanceID,
            homeLabel: existing.homeLabel,
            relayEndpoint: existing.relayEndpoint,
            fingerprint: existing.fingerprint,
            clientCertPEM: existing.clientCertPEM,
            clientKeyPEM: existing.clientKeyPEM,
            caChainPEM: existing.caChainPEM,
            relayEnrollment: existing.relayEnrollment,
            localEndpoints: endpoints,
            pairedAt: existing.pairedAt
        )

        try store.save(updated)
        hasLoadedPairingCache = true
        cachedPairing = updated
        clearDerivedCachesLocked()
        return updated
    }

    public func clearRelayAccess(
        expectedPairingGen: UInt64,
        expectedAccessGen: UInt64
    ) throws -> (pairing: StoredPairing, newAccessGen: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        guard expectedPairingGen == storedPairingGeneration,
              expectedAccessGen == storedAccessGeneration else {
            throw PairingCredentialStoreError.staleGeneration
        }
        guard let existing = cachedPairing ?? (try? store.load()) else {
            throw PairingCredentialStoreError.noPairingFound
        }
        #if SOLSTONE_SPL2
        if existing.isKeyed {
            throw PairingCredentialStoreError.staleGeneration
        }
        #endif

        let updated = StoredPairing(
            instanceID: existing.instanceID,
            homeLabel: existing.homeLabel,
            relayEndpoint: existing.relayEndpoint,
            fingerprint: existing.fingerprint,
            clientCertPEM: existing.clientCertPEM,
            clientKeyPEM: existing.clientKeyPEM,
            caChainPEM: existing.caChainPEM,
            relayEnrollment: .unavailable,
            localEndpoints: existing.localEndpoints,
            pairedAt: existing.pairedAt
        )

        try store.save(updated)
        let token = Self.identityToken(for: updated)
        hasLoadedPairingCache = true
        cachedPairing = updated
        clearDerivedCachesLocked()
        lastIdentityToken = token
        lastCredentialRevision = PairingCredentialRevision(fingerprint: updated.fingerprint, identityToken: token)
        storedAccessGeneration &+= 1
        return (pairing: updated, newAccessGen: storedAccessGeneration)
    }

    public func noteExternalPairingChange(_ pairing: StoredPairing?) throws {
        try withPendingOriginDrain { shouldDrain in
            #if SOLSTONE_BROWSER_INTAKE_PREVIEW
            browserIdentityLock.lock()
            defer { browserIdentityLock.unlock() }
            browserMutationLock?.lock()
            defer { browserMutationLock?.unlock() }
            #endif
            let token = pairing.map { Self.identityToken(for: $0) }
            lock.lock()
            #if SOLSTONE_BROWSER_INTAKE_PREVIEW
            let wasBrowserCredentialReadable = browserCredentialReadable
            browserCredentialReadable = false
            let hook = beforeIdentityMutation
            if let hook {
                lock.unlock()
                do { try hook(token) }
                catch {
                    lock.withLock { browserCredentialReadable = wasBrowserCredentialReadable }
                    throw error
                }
                lock.lock()
            }
            #endif
            hasLoadedPairingCache = true
            cachedPairing = pairing
            clearDerivedCachesLocked()
            migrationRecordCache = nil
            lastIdentityToken = token
            let revision = pairing.flatMap { current in
                token.map { PairingCredentialRevision(fingerprint: current.fingerprint, identityToken: $0) }
            }
            lastCredentialRevision = revision
            storedPairingGeneration &+= 1
            storedAccessGeneration &+= 1
            if let webOriginStore {
                if let revision {
                    if webOriginStore.reconcile(activePairingKey: revision.revision) != nil {
                        shouldDrain = true
                    }
                } else if webOriginStore.forget() != nil {
                    shouldDrain = true
                }
            }
            #if SOLSTONE_BROWSER_INTAKE_PREVIEW
            browserCredentialReadable = true
            let afterHook = afterIdentityMutation
            #endif
            lock.unlock()
            #if SOLSTONE_BROWSER_INTAKE_PREVIEW
            afterHook?(token)
            #endif
        }
    }

    static func identityToken(for pairing: StoredPairing) -> String {
        #if DEBUG || SOLSTONE_TEST_SUPPORT
        _identityTokenCounterForTesting?.increment()
        #endif
        #if SOLSTONE_SPL2
        if let keyed = pairing.keyed {
            return ["spl2-pairing-v1", pairing.instanceID, pairing.caChainPEM, pairing.clientCertPEM, keyed.handleHex].joined(separator: "\u{0}")
        }
        #endif
        // SPLKeychainStore persists ISO 8601 dates without fractional seconds.
        // Use that durable precision before and after a credential reload.
        let pairedAt = pairing.pairedAt.timeIntervalSince1970.rounded(.down)
        return ["browser-pairing-v2", journalMarkConfirmationIdentity(for: pairing), pairing.instanceID, pairing.clientCertPEM, pairing.clientKeyPEM, pairing.caChainPEM, String(pairedAt)].joined(separator: "\u{0}")
    }
}
