// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import Observation

/// Read-only discovery catalog served by the paired journal at `GET /app/sources/api/catalog`.
struct JournalDiscoveryCatalog: Codable, Equatable, Sendable {
    let version: Int
    let waiting: Waiting
    let syncs: [SyncItem]
    let categories: [Category]
    let importers: [ImporterItem]
    let devices: [DeviceItem]
    let devicesUnavailable: Bool
    let deviceSources: [DeviceSourceItem]

    enum CodingKeys: String, CodingKey {
        case version
        case waiting
        case syncs
        case categories
        case importers
        case devices
        case devicesUnavailable = "devices_unavailable"
        case deviceSources = "device_sources"
    }

    struct Waiting: Codable, Equatable, Sendable {
        let repairsCount: Int
        let stagedReviews: [StagedReview]
        let activeUploadsCount: Int

        enum CodingKeys: String, CodingKey {
            case repairsCount = "repairs_count"
            case stagedReviews = "staged_reviews"
            case activeUploadsCount = "active_uploads_count"
        }
    }

    struct StagedReview: Codable, Equatable, Sendable, Identifiable {
        let id: String
        let source: String
        let displayName: String
        let fileName: String
        let days: Int?
        let thoughts: Int?
        let href: String

        enum CodingKeys: String, CodingKey {
            case id
            case source
            case displayName = "display_name"
            case fileName = "file_name"
            case days
            case thoughts
            case href
        }
    }

    struct SyncItem: Codable, Equatable, Sendable, Identifiable {
        let slug: String
        let name: String
        let description: String
        let icon: String
        let status: String
        let statusLabel: String
        let href: String
        let synonyms: [String]

        var id: String { slug }

        enum CodingKeys: String, CodingKey {
            case slug
            case name
            case description
            case icon
            case status
            case statusLabel = "status_label"
            case href
            case synonyms
        }
    }

    struct Category: Codable, Equatable, Sendable, Identifiable {
        let slug: String
        let label: String

        var id: String { slug }
    }

    struct ImporterItem: Codable, Equatable, Sendable, Identifiable {
        let slug: String
        let name: String
        let description: String
        let icon: String
        let scopeLabel: String
        let categories: [String]
        let synonyms: [String]
        let family: [String]
        let popular: Bool
        let heavyDesktop: Bool
        let hasGuide: Bool
        /// Comma-separated extension/type accept string emitted by the journal (e.g. `".zip"`).
        let accept: String
        let href: String

        var id: String { slug }

        enum CodingKeys: String, CodingKey {
            case slug
            case name
            case description
            case icon
            case scopeLabel = "scope_label"
            case categories
            case synonyms
            case family
            case popular
            case heavyDesktop = "heavy_desktop"
            case hasGuide = "has_guide"
            case accept
            case href
        }
    }

    struct DeviceItem: Codable, Equatable, Sendable, Identifiable {
        let clientId: String
        let label: String
        let platform: String
        let kind: String
        let lastSeenAt: String?
        let activeSources: [String]

        var id: String { clientId }

        enum CodingKeys: String, CodingKey {
            case clientId = "client_id"
            case label
            case platform
            case kind
            case lastSeenAt = "last_seen_at"
            case activeSources = "active_sources"
        }
    }

    struct DeviceSourceItem: Codable, Equatable, Sendable, Identifiable {
        let slug: String
        let name: String
        let description: String
        let icon: String
        let platforms: [String]
        let scopeLabel: String
        let synonyms: [String]
        let activeOn: [String]

        var id: String { slug }

        enum CodingKeys: String, CodingKey {
            case slug
            case name
            case description
            case icon
            case platforms
            case scopeLabel = "scope_label"
            case synonyms
            case activeOn = "active_on"
        }
    }
}

protocol JournalDiscoveryCatalogTransport: Sendable {
    func sourcesCatalog(serverURL: String, locale: String) async throws -> JournalDiscoveryCatalog
}

enum JournalDiscoveryCatalogState: Equatable, Sendable {
    /// No journal is paired on this Mac (`!deckHasJournal`).
    case unpaired
    /// A journal is paired on this Mac, but the tunnel route is not admitted yet
    /// (mark confirmation pending, pairing refused, admission starting, or legacy local-only URL).
    case pairedPending
    /// A live catalog fetch is in flight; `cached` carries the last snapshot for this same pairing.
    case loading(cached: JournalDiscoveryCatalog?)
    /// Fresh catalog received from the paired journal.
    case loaded(JournalDiscoveryCatalog)
    /// The paired journal returned 404 (older journal release without `/app/sources/api/catalog`).
    case unsupported
    /// Paired and admitted, but the journal could not be reached right now (tunnel down, 5xx, decode error).
    case unavailable(cached: JournalDiscoveryCatalog?)

    var catalog: JournalDiscoveryCatalog? {
        switch self {
        case .loaded(let catalog): return catalog
        case .loading(let cached), .unavailable(let cached): return cached
        case .unpaired, .pairedPending, .unsupported: return nil
        }
    }

    /// True once this store has produced a settled answer for the current pairing
    /// (loaded, unsupported 404, or unavailable after an attempted fetch / missing route).
    var isSettledForPeerCheck: Bool {
        switch self {
        case .loaded, .unsupported, .unavailable: return true
        case .unpaired, .pairedPending, .loading: return false
        }
    }
}

/// Maps Lucide icon slugs emitted by `/app/sources/api/catalog` to valid macOS SF Symbols.
/// Every unknown future slug maps to a non-empty fallback so rows never draw blank icons.
func catalogIconSystemName(_ lucide: String) -> String {
    switch lucide.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "mail": return "envelope"
    case "file-text": return "doc.text"
    case "book-open": return "book"
    case "book": return "book.closed"
    case "map-pin": return "mappin.and.ellipse"
    case "heart-pulse": return "heart.text.square"
    case "message-square": return "bubble.left.and.bubble.right"
    case "message-circle": return "message"
    case "monitor": return "display"
    case "watch": return "applewatch"
    case "activity": return "figure.run"
    case "rss": return "dot.radiowaves.up.forward"
    case "zap": return "bolt"
    case "file": return "doc"
    case "image": return "photo"
    case "archive": return "archivebox"
    case "mic": return "mic"
    case "camera": return "camera"
    case "globe": return "globe"
    case "terminal": return "apple.terminal"
    case "calendar": return "calendar"
    case "folder": return "folder"
    case "sparkles": return "sparkles"
    default: return "square.grid.2x2"
    }
}

/// Fetches and caches `GET /app/sources/api/catalog` for the currently admitted journal pairing.
/// Identity-bound: switching pairings, clearing the journal mark, or receiving 401/403 wipes cached
/// state immediately and discards any in-flight response from the retired pairing.
@MainActor @Observable
final class JournalDiscoveryCatalogStore {
    static let automaticRefreshCooldown: TimeInterval = 60

    private(set) var state: JournalDiscoveryCatalogState = .unpaired

    private let transport: any JournalDiscoveryCatalogTransport
    private let localeProvider: @MainActor () -> String
    private let now: @MainActor () -> Date

    private var activeIdentity: String?
    private var cachedCatalog: JournalDiscoveryCatalog?
    private var lastFetchAt: Date?
    private var fetchGeneration: UInt64 = 0
    private var inFlightTask: Task<Void, Never>?
    private var revokedIdentity: String?
    /// Set when the owner clicks a journal review link from this app so returning focus
    /// refreshes immediately regardless of the 60-second automatic cooldown.
    private var pendingReviewRefreshOnFocus = false

    init(
        transport: any JournalDiscoveryCatalogTransport = UploadClient(),
        localeProvider: @escaping @MainActor () -> String = { MacStrings.language },
        now: @escaping @MainActor () -> Date = Date.init
    ) {
        self.transport = transport
        self.localeProvider = localeProvider
        self.now = now
    }

    func noteReviewLinkOpened() {
        pendingReviewRefreshOnFocus = true
    }

    func wipe() {
        cancelInFlight()
        activeIdentity = nil
        cachedCatalog = nil
        lastFetchAt = nil
        revokedIdentity = nil
        pendingReviewRefreshOnFocus = false
        state = .unpaired
    }

    func revoke(identity: String) {
        cancelInFlight()
        revokedIdentity = identity
        if activeIdentity == identity {
            cachedCatalog = nil
            lastFetchAt = nil
            state = .pairedPending
        }
    }

    /// Synchronizes pairing/admission changes without forcing an unprompted network call when
    /// nothing changed; clears stale cache whenever the pairing identity changes or drops.
    func syncPairing(hasJournal: Bool, identity: String?, route: SharedSourceRoute?) {
        if !hasJournal {
            if activeIdentity != nil || state != .unpaired {
                wipe()
            }
            return
        }

        guard let identity else {
            cancelInFlight()
            if activeIdentity != nil {
                activeIdentity = nil
                cachedCatalog = nil
                lastFetchAt = nil
            }
            state = .pairedPending
            return
        }

        if revokedIdentity == identity {
            cancelInFlight()
            cachedCatalog = nil
            lastFetchAt = nil
            activeIdentity = identity
            state = .pairedPending
            return
        }

        if activeIdentity != identity {
            cancelInFlight()
            activeIdentity = identity
            cachedCatalog = nil
            lastFetchAt = nil
            pendingReviewRefreshOnFocus = false
            revokedIdentity = nil
        }

        if route == nil {
            cancelInFlight()
            state = .unavailable(cached: cachedCatalog)
        }
    }

    /// Triggers a refresh if eligible. Automatic window-focus calls obey the 60-second cooldown
    /// unless `force` is true, staged reviews are currently cached, or a review link was recently opened.
    func refresh(
        hasJournal: Bool,
        identity: String?,
        route: SharedSourceRoute?,
        force: Bool
    ) {
        syncPairing(hasJournal: hasJournal, identity: identity, route: route)

        guard hasJournal, let identity, revokedIdentity != identity else { return }
        guard let route, route.identity == identity else {
            state = .unavailable(cached: cachedCatalog)
            return
        }

        let hasCachedReviews = !(cachedCatalog?.waiting.stagedReviews.isEmpty ?? true)
        let bypassCooldown = force || pendingReviewRefreshOnFocus || hasCachedReviews

        if !bypassCooldown, let lastFetchAt, now().timeIntervalSince(lastFetchAt) < Self.automaticRefreshCooldown {
            return
        }

        if inFlightTask != nil {
            if !force { return }
            cancelInFlight()
        }

        pendingReviewRefreshOnFocus = false
        fetchGeneration &+= 1
        let generation = fetchGeneration
        let baseURL = route.base
        let locale = localeProvider()
        let transport = self.transport
        state = .loading(cached: cachedCatalog)

        inFlightTask = Task { @MainActor [weak self] in
            do {
                let catalog = try await transport.sourcesCatalog(serverURL: baseURL, locale: locale)
                guard let self, self.fetchGeneration == generation, self.activeIdentity == identity else { return }
                self.inFlightTask = nil
                self.cachedCatalog = catalog
                self.lastFetchAt = self.now()
                self.state = .loaded(catalog)
            } catch is CancellationError {
                return
            } catch UploadError.serverError(let serverError) where serverError.statusCode == 404 {
                guard let self, self.fetchGeneration == generation, self.activeIdentity == identity else { return }
                self.inFlightTask = nil
                self.cachedCatalog = nil
                self.lastFetchAt = self.now()
                self.state = .unsupported
            } catch UploadError.serverError(let serverError) where serverError.statusCode == 401 || serverError.statusCode == 403 {
                guard let self, self.fetchGeneration == generation, self.activeIdentity == identity else { return }
                self.inFlightTask = nil
                self.revoke(identity: identity)
            } catch {
                guard let self, self.fetchGeneration == generation, self.activeIdentity == identity else { return }
                self.inFlightTask = nil
                self.lastFetchAt = self.now()
                self.state = .unavailable(cached: self.cachedCatalog)
            }
        }
    }

    func waitForPendingWork() async {
        await inFlightTask?.value
    }

    private func cancelInFlight() {
        fetchGeneration &+= 1
        inFlightTask?.cancel()
        inFlightTask = nil
    }
}
