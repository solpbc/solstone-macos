// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import Observation
import os
import SolstoneCore

public struct JournalWindowDestination: Sendable, Equatable {
    public let path: String
    public let query: String?
    public let fragment: String?

    public static let root = JournalWindowDestination(validatedPath: "/", query: nil, fragment: nil)

    public init?(path: String, query: String? = nil, fragment: String? = nil) {
        guard let normalizedPath = Self.normalizePath(path) else {
            return nil
        }
        let normalizedQuery: String?
        if let query {
            guard let value = Self.normalizeQuery(query) else { return nil }
            normalizedQuery = value
        } else {
            normalizedQuery = nil
        }
        let normalizedFragment: String?
        if let fragment {
            guard let value = Self.normalizeFragment(fragment) else { return nil }
            normalizedFragment = value
        } else {
            normalizedFragment = nil
        }
        self.init(validatedPath: normalizedPath, query: normalizedQuery, fragment: normalizedFragment)
    }

    private init(validatedPath path: String, query: String?, fragment: String?) {
        self.path = path
        self.query = query
        self.fragment = fragment
    }

    private static func normalizePath(_ raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty {
            return "/"
        }
        guard !value.contains("://"),
              !value.contains("?"),
              !value.contains("#")
        else {
            return nil
        }
        if !value.hasPrefix("/") {
            value = "/" + value
        }
        return value
    }

    private static func normalizeQuery(_ raw: String) -> String? {
        var value = raw
        if value.hasPrefix("?") {
            value.removeFirst()
        }
        guard !value.contains("#") else { return nil }
        return value.isEmpty ? nil : value
    }

    private static func normalizeFragment(_ raw: String) -> String? {
        var value = raw
        if value.hasPrefix("#") {
            value.removeFirst()
        }
        guard !value.contains("#") else { return nil }
        return value.isEmpty ? nil : value
    }

    /// Parses and allowlists a relative journal `href` emitted by `/app/sources/api/catalog`.
    /// Splits `path`, `query`, and `fragment` before validation so `?`/`#` never enter `path`,
    /// and rejects off-origin URLs, traversal segments, and arbitrary paths.
    public init?(catalogHref raw: String) {
        guard !raw.isEmpty,
              raw.hasPrefix("/"),
              !raw.hasPrefix("//"),
              !raw.contains("://"),
              !raw.contains("\\"),
              !raw.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) })
        else {
            return nil
        }
        let lowered = raw.lowercased()
        guard !lowered.contains(".."),
              !lowered.contains("%2e"),
              !lowered.contains("%2f"),
              !lowered.contains("%5c")
        else {
            return nil
        }

        let beforeFragment: String
        let fragment: String?
        if let hashIndex = raw.firstIndex(of: "#") {
            let afterHash = raw[raw.index(after: hashIndex)...]
            guard !afterHash.contains("#"), !afterHash.isEmpty else { return nil }
            beforeFragment = String(raw[..<hashIndex])
            fragment = String(afterHash)
        } else {
            beforeFragment = raw
            fragment = nil
        }

        let path: String
        let query: String?
        if let queryIndex = beforeFragment.firstIndex(of: "?") {
            let afterQuery = beforeFragment[beforeFragment.index(after: queryIndex)...]
            guard !afterQuery.isEmpty, !afterQuery.contains("?") else { return nil }
            path = String(beforeFragment[..<queryIndex])
            query = String(afterQuery)
        } else {
            path = beforeFragment
            query = nil
        }

        let allowed: Bool = {
            if path == "/app/sources/" {
                if query == nil && (fragment == nil || fragment == "add") { return true }
                if (fragment == nil || fragment == "add"), let query, query.hasPrefix("add=") {
                    return Self.isValidCatalogSlug(String(query.dropFirst(4)))
                }
                return false
            }
            if path.hasPrefix("/app/sources/") {
                let slug = String(path.dropFirst("/app/sources/".count))
                return query == nil && fragment == nil && Self.isValidCatalogSlug(slug)
            }
            if path == "/app/import/" {
                if query == nil && fragment == nil { return true }
                if query == "action=drop" && fragment == nil { return true }
                if fragment == nil, let query, query.hasPrefix("source=") {
                    return Self.isValidCatalogSlug(String(query.dropFirst(7)))
                }
                if query == nil, let fragment, fragment.hasPrefix("guide/") {
                    return Self.isValidCatalogSlug(String(fragment.dropFirst(6)))
                }
                return false
            }
            if path.hasPrefix("/app/import/") {
                let id = String(path.dropFirst("/app/import/".count))
                return query == nil && fragment == nil && isValidImportID(id)
            }
            return false
        }()

        guard allowed else { return nil }
        self.init(path: path, query: query, fragment: fragment)
    }

    private static func isValidCatalogSlug(_ slug: String) -> Bool {
        guard (1...64).contains(slug.utf8.count) else { return false }
        return slug.utf8.allSatisfy { byte in
            (byte >= 0x61 && byte <= 0x7A) // a-z
                || (byte >= 0x30 && byte <= 0x39) // 0-9
                || byte == 0x2D // -
                || byte == 0x5F // _
        }
    }
}

internal struct SameMacHeldSocialJoinIntent: Sendable, Equatable {
    let spaceRef: String
    let reason: SocialJoinHeldReason
}

internal struct JournalOpenIntent: Sendable, Equatable, Identifiable {
    let id: UInt64
    let destination: JournalWindowDestination
    let sameMacHeldSocialJoin: SameMacHeldSocialJoinIntent?

    init(
        id: UInt64,
        destination: JournalWindowDestination,
        sameMacHeldSocialJoin: SameMacHeldSocialJoinIntent? = nil
    ) {
        self.id = id
        self.destination = destination
        self.sameMacHeldSocialJoin = sameMacHeldSocialJoin
    }
}

internal enum JournalWindowAXState: CaseIterable, Sendable, Equatable {
    case held
    case loading
    case loaded
    case error
    case linkDown
    case socialJoinHeld
}

internal enum JournalWindowVerdictClass: Sendable, Equatable {
    case transient
    case nonTransient
}

internal enum JournalWindowOverlayAction: Equatable {
    case none
    case retry
    case openSettings
    case connectJournal
    case confirmMark
}

func journalWindowVerdictClass(
    failureCause: JournalConnectionFailureCause?,
    axToken: String
) -> JournalWindowVerdictClass {
    guard let failureCause else {
        if axToken == PairingConnectionAXState.connecting.axToken {
            return .transient
        }
        if axToken == PairingConnectionAXState.connected.axToken {
            return .transient
        }
        return .nonTransient
    }

    switch failureCause {
    case .noRoute, .unreachable, .loopbackUnavailable:
        return .transient
    case .revoked, .keychainUnavailable, .mismatch, .notServing, .notEntitled:
        return .nonTransient
    }
}

private func journalWindowOverlayAction(
    failureCause: JournalConnectionFailureCause?,
    axToken: String
) -> JournalWindowOverlayAction {
    guard let failureCause else {
        if axToken == PairingConnectionAXState.connecting.axToken {
            return .none
        }
        if axToken == PairingConnectionAXState.connected.axToken {
            return .none
        }
        return .connectJournal
    }

    switch failureCause {
    case .noRoute, .unreachable, .loopbackUnavailable:
        return .retry
    case .revoked, .keychainUnavailable, .mismatch, .notServing:
        return .openSettings
    case .notEntitled:
        return .none
    }
}

internal struct JournalWindowLoadCommand: Sendable, Equatable {
    let url: URL
    let baseURL: URL
    let generation: UInt64
}

internal enum JournalWindowNavigationFailure: Sendable, Equatable {
    case selfInflictedCancellation
    case other
}

internal enum JournalWindowNavigationEvent: Sendable, Equatable {
    case started(generation: UInt64)
    case committed(generation: UInt64)
    case finished(generation: UInt64)
    case failed(generation: UInt64, failure: JournalWindowNavigationFailure)
    case contentProcessTerminated(generation: UInt64)

    var generation: UInt64 {
        switch self {
        case .started(let generation),
             .committed(let generation),
             .finished(let generation),
             .failed(let generation, _),
             .contentProcessTerminated(let generation):
            return generation
        }
    }
}

internal struct JournalWindowComposition: Sendable, Equatable {
    private(set) var state: JournalWindowAXState = .held
    private(set) var destination: JournalWindowDestination = .root
    private(set) var generation: UInt64 = 0
    private(set) var currentBaseURL: URL?
    private(set) var loadCommand: JournalWindowLoadCommand?
    private(set) var hasDisplayedContent = false
    private(set) var committedBaseURL: URL?
    private(set) var committedDestination: JournalWindowDestination?
    private(set) var socialJoinHeldCard: SocialJoinHeldCardState?

    var showsWebView: Bool { state != .held && state != .socialJoinHeld }

    mutating func open(
        destination newDestination: JournalWindowDestination,
        resolvedBase: ResolvedHomeBase,
        verdictClass: JournalWindowVerdictClass = .transient
    ) -> JournalWindowLoadCommand? {
        destination = newDestination
        socialJoinHeldCard = nil
        return beginLoad(resolvedBase: resolvedBase, verdictClass: verdictClass, forceLoad: true)
    }

    mutating func reload(
        resolvedBase: ResolvedHomeBase,
        verdictClass: JournalWindowVerdictClass = .transient
    ) -> JournalWindowLoadCommand? {
        if state == .socialJoinHeld {
            return nil
        }
        if case .url(let base) = resolvedBase,
           let candidate = Self.composeLoadCommand(
               base: base,
               destination: destination,
               generation: generation
           ),
           candidate.baseURL == currentBaseURL,
           state == .loading || state == .loaded {
            return nil
        }

        return beginLoad(resolvedBase: resolvedBase, verdictClass: verdictClass)
    }

    mutating func revokeRoute() {
        generation &+= 1
        state = .held
        currentBaseURL = nil
        loadCommand = nil
        socialJoinHeldCard = nil
        hasDisplayedContent = false
        committedBaseURL = nil
        committedDestination = nil
    }

    mutating func beginSocialProbe(destination newDestination: JournalWindowDestination) -> UInt64 {
        destination = newDestination
        generation &+= 1
        state = .loading
        loadCommand = nil
        socialJoinHeldCard = nil
        return generation
    }

    mutating func restoreAfterNoOpSocialProbe(
        destination retainedDestination: JournalWindowDestination,
        previousState: JournalWindowAXState,
        resolvedBase: ResolvedHomeBase,
        verdictClass: JournalWindowVerdictClass
    ) -> JournalWindowLoadCommand? {
        destination = retainedDestination
        if case .url(let base) = resolvedBase,
           let candidate = Self.composeLoadCommand(
               base: base,
               destination: retainedDestination,
               generation: generation
           ),
           candidate.baseURL == currentBaseURL,
           previousState == .loaded || previousState == .linkDown {
            state = .loaded
            return nil
        }
        return beginLoad(resolvedBase: resolvedBase, verdictClass: verdictClass)
    }

    mutating func showSocialJoinHeld(
        _ card: SocialJoinHeldCardState,
        destination newDestination: JournalWindowDestination
    ) {
        destination = newDestination
        generation &+= 1
        state = .socialJoinHeld
        socialJoinHeldCard = card
        currentBaseURL = nil
        loadCommand = nil
        clearDisplayedContentLatch()
    }

    mutating func beginSocialJoinHeldRetry(_ card: SocialJoinHeldCardState) -> UInt64 {
        generation &+= 1
        state = .socialJoinHeld
        socialJoinHeldCard = card
        return generation
    }

    mutating func updateSocialJoinHeld(_ card: SocialJoinHeldCardState) {
        state = .socialJoinHeld
        socialJoinHeldCard = card
    }

    mutating func failBeforeLoad(destination newDestination: JournalWindowDestination) {
        destination = newDestination
        generation &+= 1
        state = .error
        loadCommand = nil
        socialJoinHeldCard = nil
    }

    mutating func beginDirectLoad(url: URL, baseURL: URL) -> JournalWindowLoadCommand {
        if let derived = Self.destination(for: url, relativeTo: baseURL) {
            destination = derived
        }
        generation += 1
        state = .loading
        currentBaseURL = baseURL
        socialJoinHeldCard = nil
        let command = JournalWindowLoadCommand(url: url, baseURL: baseURL, generation: generation)
        loadCommand = command
        return command
    }

    mutating func beginUserInitiatedNavigation(url: URL, baseURL: URL) -> UInt64 {
        applyNavigationContinuation(url: url, baseURL: baseURL)
        generation += 1
        loadCommand = nil
        return generation
    }

    mutating func continueCurrentNavigation(url: URL, baseURL: URL) {
        applyNavigationContinuation(url: url, baseURL: baseURL)
    }

    @discardableResult
    mutating func applySameDocumentNavigation(url: URL, baseURL: URL) -> Bool {
        let derived = Self.destination(for: url, relativeTo: baseURL)
        if state == .loading {
            guard hasDisplayedContent, let derived else { return false }
            let pendingDestination: JournalWindowDestination? = {
                if let loadCommand {
                    return Self.destination(for: loadCommand.url, relativeTo: loadCommand.baseURL)
                }
                return destination
            }()
            guard let pendingDestination,
                  Self.destinationsMatchIgnoringFragment(derived, pendingDestination)
            else {
                // An unrelated same-document anchor fired while a cross-document load is in flight.
                return false
            }
            destination = derived
            currentBaseURL = baseURL
            state = .loaded
            return true
        }
        if let derived {
            destination = derived
        }
        currentBaseURL = baseURL
        return false
    }

    mutating func noteMainFrameCommit(committedURL: URL?) {
        hasDisplayedContent = true
        if let base = currentBaseURL {
            committedBaseURL = base
            if let committedURL, let derived = Self.destination(for: committedURL, relativeTo: base) {
                committedDestination = derived
            }
        }
    }

    mutating func restoreCommittedDestination() {
        if let committedDestination {
            destination = committedDestination
        }
    }

    mutating func handle(_ event: JournalWindowNavigationEvent) {
        guard event.generation == generation else { return }
        if state == .socialJoinHeld { return }

        if state == .linkDown {
            switch event {
            case .started, .committed, .finished, .failed:
                return
            case .contentProcessTerminated:
                enterHeld()
                return
            }
        }

        switch event {
        case .started, .committed:
            state = .loading
        case .finished:
            state = .loaded
        case .failed(_, let failure):
            switch failure {
            case .selfInflictedCancellation:
                state = hasDisplayedContent ? .loaded : .error
            case .other:
                state = .error
            }
        case .contentProcessTerminated:
            clearDisplayedContentLatch()
            state = .error
        }
    }

    mutating func handleUnregisteredFailure(isSelfInflictedCancellation: Bool) {
        guard state == .loading,
              loadCommand != nil,
              !isSelfInflictedCancellation
        else {
            return
        }
        state = .error
    }

    private mutating func beginLoad(
        resolvedBase: ResolvedHomeBase,
        verdictClass: JournalWindowVerdictClass,
        forceLoad: Bool = false
    ) -> JournalWindowLoadCommand? {
        if case .url(let base) = resolvedBase,
           let command = Self.composeLoadCommand(
            base: base,
            destination: destination,
            generation: generation &+ 1
           ) {
            if !forceLoad, state == .linkDown, shouldRecoverToLoaded(command: command) {
                generation += 1
                state = .loaded
                loadCommand = nil
                return nil
            }

            generation += 1
            state = .loading
            currentBaseURL = command.baseURL
            loadCommand = command
            return command
        }

        generation += 1
        loadCommand = nil
        if hasDisplayedContent, verdictClass == .transient {
            state = .linkDown
            return nil
        }

        enterHeld()
        return nil
    }

    private func shouldRecoverToLoaded(command: JournalWindowLoadCommand) -> Bool {
        guard let committedBaseURL, let committedDestination else {
            return false
        }
        return command.baseURL == committedBaseURL
            && Self.destinationsMatchIgnoringFragment(destination, committedDestination)
    }

    private mutating func enterHeld() {
        state = .held
        currentBaseURL = nil
        loadCommand = nil
        socialJoinHeldCard = nil
        clearDisplayedContentLatch()
    }

    private mutating func clearDisplayedContentLatch() {
        hasDisplayedContent = false
        committedBaseURL = nil
        committedDestination = nil
    }

    static func destinationsMatchIgnoringFragment(
        _ lhs: JournalWindowDestination,
        _ rhs: JournalWindowDestination
    ) -> Bool {
        lhs.path == rhs.path && lhs.query == rhs.query
    }

    private mutating func applyNavigationContinuation(url: URL, baseURL: URL) {
        if let derived = Self.destination(for: url, relativeTo: baseURL) {
            destination = derived
        }
        state = .loading
        currentBaseURL = baseURL
    }

    static func composeLoadCommand(
        base: String,
        destination: JournalWindowDestination,
        generation: UInt64
    ) -> JournalWindowLoadCommand? {
        guard var baseComponents = URLComponents(string: base),
              let scheme = baseComponents.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              baseComponents.host != nil
        else {
            return nil
        }

        let basePath = baseComponents.percentEncodedPath
        let destinationPath = destination.path
        let joinedPath: String
        if basePath.isEmpty || basePath == "/" {
            joinedPath = destinationPath
        } else {
            joinedPath = basePath.trimmingTrailingSlashes() + destinationPath
        }

        baseComponents.percentEncodedPath = joinedPath.isEmpty ? "/" : joinedPath
        baseComponents.percentEncodedQuery = destination.query
        baseComponents.percentEncodedFragment = destination.fragment

        guard let url = baseComponents.url else { return nil }

        var baseOnly = baseComponents
        baseOnly.percentEncodedPath = basePath.isEmpty ? "/" : basePath
        baseOnly.percentEncodedQuery = nil
        baseOnly.percentEncodedFragment = nil
        guard let baseURL = baseOnly.url else { return nil }

        return JournalWindowLoadCommand(url: url, baseURL: baseURL, generation: generation)
    }

    static func destination(for url: URL, relativeTo baseURL: URL) -> JournalWindowDestination? {
        guard let origin = JournalWindowOrigin(url: baseURL),
              origin == JournalWindowOrigin(url: url)
        else {
            return nil
        }

        let basePath = (URLComponents(url: baseURL, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? "")
            .trimmingTrailingSlashes()
        var path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? ""
        if !basePath.isEmpty, path.hasPrefix(basePath) {
            path.removeFirst(basePath.count)
        }
        if path.isEmpty {
            path = "/"
        }
        if !path.hasPrefix("/") {
            path = "/" + path
        }

        return JournalWindowDestination(
            path: path,
            query: url.query,
            fragment: url.fragment
        )
    }
}

@MainActor
@Observable
internal final class JournalWindowSession {
    typealias ResolveHomeBase = @MainActor @Sendable () async -> ResolvedHomeBase
    typealias ConnectionVerdictProvider = @MainActor () -> JournalConnectionVerdict
    typealias PairingBusyProvider = @MainActor () -> Bool
    typealias RecoveryDispatch = @MainActor (JournalConnectionRecoveryAction) async -> Void
    typealias SettingsRouter = @MainActor () -> Void
    typealias RouteAuthorityProvider = @MainActor () -> Bool
    typealias MarkHeldProvider = @MainActor () -> Bool
    typealias MarkConfirmRouter = @MainActor () -> Void
    typealias SocialStatusProbeProvider = @Sendable (String) async -> SocialStatusProbeResult
    typealias SameMacSocialStatusProbeProvider = @Sendable () async -> SameMacSocialStatusProbeOutcome
    typealias SameMacBrowserOpenHandler = @MainActor @Sendable (String) async -> Bool
    typealias SocialFeedbackAnnouncer = @MainActor (String) -> Void
    typealias WindowDismissHandler = @MainActor () -> Void

    private let resolveHomeBase: ResolveHomeBase
    private let connectionVerdict: ConnectionVerdictProvider
    private let pairingBusy: PairingBusyProvider
    private let recover: RecoveryDispatch
    private let openSettings: SettingsRouter
    private let routeAuthority: RouteAuthorityProvider
    private let markHeld: MarkHeldProvider
    private let confirmMark: MarkConfirmRouter
    private let heldSocialJoinStore: any HeldSocialJoinStoring
    private let probeSocialStatus: SocialStatusProbeProvider
    private let probeSameMacSocialStatus: SameMacSocialStatusProbeProvider
    private let openSameMacBrowserTarget: SameMacBrowserOpenHandler
    private let announceSocialJoinFeedback: SocialFeedbackAnnouncer
    private let dismissWindow: WindowDismissHandler
    private var composition = JournalWindowComposition() {
        didSet {
            if composition.state != .linkDown, linkDownInteractionAttempted {
                linkDownInteractionAttempted = false
            }
        }
    }
    private var actionSequence: UInt64 = 0
    private var activeSocialProbeSequence: UInt64?
    private(set) var linkDownInteractionAttempted = false

    var state: JournalWindowAXState { composition.state }
    var destination: JournalWindowDestination { composition.destination }
    var generation: UInt64 { composition.generation }
    var loadCommand: JournalWindowLoadCommand? { composition.loadCommand }
    var currentBaseURL: URL? { composition.currentBaseURL }
    var hasDisplayedContent: Bool { composition.hasDisplayedContent }
    var committedBaseURL: URL? { composition.committedBaseURL }
    var committedDestination: JournalWindowDestination? { composition.committedDestination }
    var showsWebView: Bool { composition.showsWebView }
    var socialJoinHeldCard: SocialJoinHeldCardState? { composition.socialJoinHeldCard }

    var isMarkHeld: Bool { markHeld() }
    func headline(routeRevoked: Bool) -> String {
        if isMarkHeld { return MacStrings.macos_copy_journalmarkheld() }
        if routeRevoked && isTransientConnectingVerdict {
            return MacStrings.macos_desktopshellmodel_pairagain()
        }
        return liveVerdict.message
    }
    var headline: String { headline(routeRevoked: false) }
    func caption(routeRevoked: Bool) -> String? {
        if isMarkHeld { return MacStrings.macos_copy_journalmarkheldcaption() }
        if routeRevoked && isTransientConnectingVerdict { return nil }
        return liveVerdict.caption
    }
    var caption: String? { caption(routeRevoked: false) }
    func overlayAction(routeRevoked: Bool) -> JournalWindowOverlayAction {
        if isMarkHeld { return .confirmMark }
        if routeRevoked && isTransientConnectingVerdict { return .openSettings }
        return journalWindowOverlayAction(failureCause: liveVerdict.failureCause, axToken: liveVerdict.axToken)
    }
    var overlayAction: JournalWindowOverlayAction { overlayAction(routeRevoked: false) }
    func overlayButtonTitle(routeRevoked: Bool) -> String? {
        switch overlayAction(routeRevoked: routeRevoked) {
        case .none:
            return nil
        case .retry:
            return UICopy.JOURNAL_WINDOW_RETRY
        case .openSettings:
            return UICopy.SETTINGS_SETUP_JOURNAL_APP_ACTION
        case .connectJournal:
            return UICopy.SETTINGS_SETUP_JOURNAL_LINK_ACTION
        case .confirmMark:
            return MacStrings.macos_desktopstatuspane_confirmthemark()
        }
    }
    var overlayButtonTitle: String? { overlayButtonTitle(routeRevoked: false) }
    var isPairingBusy: Bool { pairingBusy() }
    var retryEnabled: Bool { overlayAction == .retry && !isPairingBusy }
    var isTransientConnectingVerdict: Bool {
        guard !isMarkHeld, liveVerdict.failureCause == nil else { return false }
        return liveVerdict.axToken == PairingConnectionAXState.connecting.axToken
            || liveVerdict.axToken == PairingConnectionAXState.connected.axToken
    }

    func showsHonestyOverlay(routeRevoked: Bool) -> Bool {
        if let card = socialJoinHeldCard, !routeRevoked || card.opensInSameMacBrowser {
            return false
        }
        if routeRevoked {
            return true
        }
        switch state {
        case .held:
            return true
        case .linkDown:
            return !isTransientConnectingVerdict || linkDownInteractionAttempted
        case .loading, .loaded, .error, .socialJoinHeld:
            return false
        }
    }

    var showsLoadingOverlay: Bool {
        state == .loading && (!hasDisplayedContent || activeSocialProbeSequence != nil)
    }

    var mayUsePage: Bool { routeAuthority() && !isMarkHeld }
    @ObservationIgnored private(set) var blockedReconnect: Task<Void, Never>?
    private var waking = false

    func noteLinkDownInteractionAttempted() {
        guard composition.state == .linkDown, !linkDownInteractionAttempted else { return }
        linkDownInteractionAttempted = true
        blockedReconnect = Task { [weak self] in
            guard let self, self.linkDownInteractionAttempted else { return }
            await self.wake()
        }
    }

    func wake() async {
        guard !waking, mayUsePage else { return }
        waking = true
        defer { waking = false }
        await recover(.coalescedReconnect)
    }

    func rememberReadingPlace(_ url: URL?) {
        guard state == .loaded, let url, let base = currentBaseURL,
              let target = JournalWindowComposition.destination(for: url, relativeTo: base),
              target.path.hasPrefix("/app/"), SocialJoinLink.spaceRef(from: target) == nil else { return }
        composition.noteMainFrameCommit(committedURL: url)
        composition.restoreCommittedDestination()
    }

    private var liveVerdict: JournalConnectionVerdict { connectionVerdict() }

    init(
        resolveHomeBase: @escaping ResolveHomeBase,
        connectionVerdict: @escaping ConnectionVerdictProvider = { .neutral },
        pairingBusy: @escaping PairingBusyProvider = { false },
        recover: @escaping RecoveryDispatch = { _ in },
        openSettings: @escaping SettingsRouter = {},
        routeAuthority: @escaping RouteAuthorityProvider = { true },
        markHeld: @escaping MarkHeldProvider = { false },
        confirmMark: @escaping MarkConfirmRouter = {},
        heldSocialJoinStore: any HeldSocialJoinStoring = InMemoryHeldSocialJoinStore(),
        probeSocialStatus: @escaping SocialStatusProbeProvider = { base in
            await SocialStatusProbe.probeLoopback(baseURL: base)
        },
        probeSameMacSocialStatus: @escaping SameMacSocialStatusProbeProvider = {
            await SocialStatusProbe.probeSameMac(anchor: .ownJournal)
        },
        openSameMacBrowserTarget: @escaping SameMacBrowserOpenHandler = { _ in false },
        announceSocialJoinFeedback: @escaping SocialFeedbackAnnouncer = { _ in },
        dismissWindow: @escaping WindowDismissHandler = {}
    ) {
        self.resolveHomeBase = resolveHomeBase
        self.connectionVerdict = connectionVerdict
        self.pairingBusy = pairingBusy
        self.recover = recover
        self.openSettings = openSettings
        self.routeAuthority = routeAuthority
        self.markHeld = markHeld
        self.confirmMark = confirmMark
        self.heldSocialJoinStore = heldSocialJoinStore
        self.probeSocialStatus = probeSocialStatus
        self.probeSameMacSocialStatus = probeSameMacSocialStatus
        self.openSameMacBrowserTarget = openSameMacBrowserTarget
        self.announceSocialJoinFeedback = announceSocialJoinFeedback
        self.dismissWindow = dismissWindow
    }

    @discardableResult
    func open(intent: JournalOpenIntent) async -> JournalWindowLoadCommand? {
        if let sameMacHeld = intent.sameMacHeldSocialJoin {
            presentSameMacHeldSocialJoin(sameMacHeld, destination: intent.destination)
            return nil
        }
        return await open(destination: intent.destination)
    }

    func presentSameMacHeldSocialJoin(
        _ held: SameMacHeldSocialJoinIntent,
        destination: JournalWindowDestination
    ) {
        actionSequence &+= 1
        composition.showSocialJoinHeld(
            SocialJoinHeldCardState(
                spaceRef: held.spaceRef,
                reason: held.reason,
                feedback: .none,
                deliveryMode: .sameMacBrowser
            ),
            destination: destination
        )
    }

    @discardableResult
    func open(destination: JournalWindowDestination) async -> JournalWindowLoadCommand? {
        if let spaceRef = SocialJoinLink.spaceRef(from: destination) {
            heldSocialJoinStore.save(spaceRef)
            return await openExplicitSocialJoin(spaceRef: spaceRef, destination: destination)
        }
        if destination == .root, let heldSpaceRef = heldSocialJoinStore.load() {
            return await openRootWithHeldSocialJoin(spaceRef: heldSpaceRef)
        }
        if destination == .root,
           composition.hasDisplayedContent,
           composition.state == .loaded || composition.state == .loading || composition.state == .linkDown {
            return await reloadRetainedDestination()
        }
        return await openDirectDestination(destination)
    }

    @discardableResult
    func reloadRetainedDestination() async -> JournalWindowLoadCommand? {
        if composition.state == .socialJoinHeld || activeSocialProbeSequence != nil {
            return nil
        }
        if let spaceRef = SocialJoinLink.spaceRef(from: composition.destination),
           !composition.hasDisplayedContent,
           heldSocialJoinStore.load() == spaceRef {
            return await openExplicitSocialJoin(spaceRef: spaceRef, destination: composition.destination)
        }
        if composition.destination == .root,
           !composition.hasDisplayedContent,
           composition.state == .held || composition.state == .error,
           let heldSpaceRef = heldSocialJoinStore.load() {
            return await openRootWithHeldSocialJoin(spaceRef: heldSpaceRef)
        }
        guard routeAuthority() else {
            composition.revokeRoute()
            return nil
        }
        let sequence = nextActionSequence()
        let resolved = await resolveHomeBase()
        guard !Task.isCancelled, actionSequence == sequence else { return nil }
        guard routeAuthority() else {
            composition.revokeRoute()
            return nil
        }
        logBaseOutcome(resolved)
        let command = composition.reload(resolvedBase: resolved, verdictClass: currentVerdictClass())
        logLoadCommand(command)
        return command
    }

    func routeAuthorityDidChange() {
        guard !routeAuthority() else { return }
        if composition.socialJoinHeldCard?.opensInSameMacBrowser == true {
            return
        }
        actionSequence &+= 1
        activeSocialProbeSequence = nil
        composition.revokeRoute()
    }

    /// Drops any prior pairing's load command when the active persistent WebView
    /// data store changes within a single render pass so the new WebView cannot
    /// load a command composed for the retired pairing.
    func websiteDataStoreDidChange() {
        if composition.socialJoinHeldCard?.opensInSameMacBrowser == true {
            return
        }
        actionSequence &+= 1
        activeSocialProbeSequence = nil
        composition.revokeRoute()
    }

    @discardableResult
    func retry() async -> JournalWindowLoadCommand? {
        if composition.state == .socialJoinHeld {
            return await retrySocialJoin()
        }
        if let spaceRef = SocialJoinLink.spaceRef(from: composition.destination),
           !composition.hasDisplayedContent {
            return await openExplicitSocialJoin(spaceRef: spaceRef, destination: composition.destination)
        }
        if composition.destination == .root,
           !composition.hasDisplayedContent,
           let heldSpaceRef = heldSocialJoinStore.load() {
            return await openRootWithHeldSocialJoin(spaceRef: heldSpaceRef)
        }
        return await reloadRetainedDestination()
    }

    @discardableResult
    func retrySocialJoin() async -> JournalWindowLoadCommand? {
        guard let card = composition.socialJoinHeldCard, !card.isProbing else { return nil }
        let sequence = nextActionSequence()
        let checking = SocialJoinHeldCardState(
            spaceRef: card.spaceRef,
            reason: card.reason,
            feedback: .checking,
            deliveryMode: card.deliveryMode
        )
        let probeGeneration = composition.beginSocialJoinHeldRetry(checking)

        if card.opensInSameMacBrowser {
            let outcome = await probeSameMacSocialStatus()
            guard !Task.isCancelled, actionSequence == sequence, composition.generation == probeGeneration else {
                return nil
            }
            switch outcome.probeResult {
            case .supported:
                if let target = SocialJoinLink.browserTarget(forSpaceRef: card.spaceRef),
                   await openSameMacBrowserTarget(target) {
                    guard !Task.isCancelled, actionSequence == sequence else { return nil }
                    heldSocialJoinStore.clearIfMatching(card.spaceRef)
                    composition.revokeRoute()
                    dismissWindow()
                    return nil
                }
                guard !Task.isCancelled, actionSequence == sequence else { return nil }
                applySocialJoinRetryFeedback(
                    spaceRef: card.spaceRef,
                    reason: card.reason,
                    feedback: .unreachable,
                    deliveryMode: .sameMacBrowser
                )
                return nil
            case .needsUpdate:
                applySocialJoinRetryFeedback(
                    spaceRef: card.spaceRef,
                    reason: .needsUpdate,
                    feedback: .stillNeedsUpdate,
                    deliveryMode: .sameMacBrowser
                )
                return nil
            case .notReady:
                applySocialJoinRetryFeedback(
                    spaceRef: card.spaceRef,
                    reason: .notReady,
                    feedback: .stillNotReady,
                    deliveryMode: .sameMacBrowser
                )
                return nil
            case .unreachable:
                applySocialJoinRetryFeedback(
                    spaceRef: card.spaceRef,
                    reason: card.reason,
                    feedback: .unreachable,
                    deliveryMode: .sameMacBrowser
                )
                return nil
            }
        }

        guard routeAuthority() else {
            composition.revokeRoute()
            return nil
        }
        let resolved = await resolveHomeBase()
        guard !Task.isCancelled, actionSequence == sequence, composition.generation == probeGeneration else {
            return nil
        }
        guard routeAuthority() else {
            composition.revokeRoute()
            return nil
        }
        logBaseOutcome(resolved)
        guard case .url(let base) = resolved else {
            applySocialJoinRetryFeedback(
                spaceRef: card.spaceRef,
                reason: card.reason,
                feedback: .unreachable,
                deliveryMode: .journalWindow
            )
            return nil
        }

        let result = await probeSocialStatus(base)
        guard !Task.isCancelled, actionSequence == sequence, composition.generation == probeGeneration else {
            return nil
        }
        guard routeAuthority() else {
            composition.revokeRoute()
            return nil
        }

        switch result {
        case .supported:
            guard let joinDestination = SocialJoinLink.destination(forSpaceRef: card.spaceRef) else {
                return nil
            }
            let command = composition.open(
                destination: joinDestination,
                resolvedBase: resolved,
                verdictClass: currentVerdictClass()
            )
            if command != nil {
                heldSocialJoinStore.clearIfMatching(card.spaceRef)
            }
            logLoadCommand(command)
            return command
        case .needsUpdate:
            applySocialJoinRetryFeedback(
                spaceRef: card.spaceRef,
                reason: .needsUpdate,
                feedback: .stillNeedsUpdate,
                deliveryMode: .journalWindow
            )
            return nil
        case .notReady:
            applySocialJoinRetryFeedback(
                spaceRef: card.spaceRef,
                reason: .notReady,
                feedback: .stillNotReady,
                deliveryMode: .journalWindow
            )
            return nil
        case .unreachable:
            applySocialJoinRetryFeedback(
                spaceRef: card.spaceRef,
                reason: card.reason,
                feedback: .unreachable,
                deliveryMode: .journalWindow
            )
            return nil
        }
    }

    @discardableResult
    func openJournalKeepingHeldInvite() async -> JournalWindowLoadCommand? {
        if let card = composition.socialJoinHeldCard, card.opensInSameMacBrowser {
            let sequence = nextActionSequence()
            if card.isProbing {
                composition.updateSocialJoinHeld(SocialJoinHeldCardState(
                    spaceRef: card.spaceRef,
                    reason: card.reason,
                    feedback: .none,
                    deliveryMode: .sameMacBrowser
                ))
            }
            let opened = await openSameMacBrowserTarget("/")
            guard !Task.isCancelled, actionSequence == sequence else { return nil }
            if !opened {
                applySocialJoinRetryFeedback(
                    spaceRef: card.spaceRef,
                    reason: card.reason,
                    feedback: .unreachable,
                    deliveryMode: .sameMacBrowser
                )
            }
            return nil
        }
        return await openDirectDestination(.root)
    }

    @discardableResult
    func discardHeldSocialJoin() async -> JournalWindowLoadCommand? {
        let card = composition.socialJoinHeldCard
        if let spaceRef = card?.spaceRef {
            heldSocialJoinStore.clearIfMatching(spaceRef)
        } else {
            heldSocialJoinStore.clear()
        }
        if card?.opensInSameMacBrowser == true {
            let sequence = nextActionSequence()
            _ = await openSameMacBrowserTarget("/")
            guard !Task.isCancelled, actionSequence == sequence else { return nil }
            composition.revokeRoute()
            dismissWindow()
            return nil
        }
        return await openDirectDestination(.root)
    }

    private func openDirectDestination(_ destination: JournalWindowDestination) async -> JournalWindowLoadCommand? {
        let sequence = nextActionSequence()
        guard routeAuthority() else {
            composition.revokeRoute()
            return nil
        }
        let resolved = await resolveHomeBase()
        guard !Task.isCancelled, actionSequence == sequence else { return nil }
        guard routeAuthority() else {
            composition.revokeRoute()
            return nil
        }
        logBaseOutcome(resolved)
        let command = composition.open(
            destination: destination,
            resolvedBase: resolved,
            verdictClass: currentVerdictClass()
        )
        logLoadCommand(command)
        return command
    }

    private func openExplicitSocialJoin(
        spaceRef: String,
        destination: JournalWindowDestination
    ) async -> JournalWindowLoadCommand? {
        let sequence = nextActionSequence()
        guard routeAuthority() else {
            composition.revokeRoute()
            return nil
        }
        let resolved = await resolveHomeBase()
        guard !Task.isCancelled, actionSequence == sequence else { return nil }
        guard routeAuthority() else {
            composition.revokeRoute()
            return nil
        }
        logBaseOutcome(resolved)
        guard case .url(let base) = resolved else {
            let command = composition.open(
                destination: destination,
                resolvedBase: .held,
                verdictClass: currentVerdictClass()
            )
            logLoadCommand(command)
            return command
        }

        let probeGeneration = composition.beginSocialProbe(destination: destination)
        activeSocialProbeSequence = sequence
        defer {
            if activeSocialProbeSequence == sequence {
                activeSocialProbeSequence = nil
            }
        }
        let result = await probeSocialStatus(base)
        guard !Task.isCancelled, actionSequence == sequence, composition.generation == probeGeneration else {
            return nil
        }
        guard routeAuthority() else {
            composition.revokeRoute()
            return nil
        }

        switch result {
        case .supported:
            let command = composition.open(
                destination: destination,
                resolvedBase: resolved,
                verdictClass: currentVerdictClass()
            )
            if command != nil {
                heldSocialJoinStore.clearIfMatching(spaceRef)
            }
            logLoadCommand(command)
            return command
        case .needsUpdate:
            composition.showSocialJoinHeld(
                SocialJoinHeldCardState(spaceRef: spaceRef, reason: .needsUpdate),
                destination: destination
            )
            return nil
        case .notReady:
            composition.showSocialJoinHeld(
                SocialJoinHeldCardState(spaceRef: spaceRef, reason: .notReady),
                destination: destination
            )
            return nil
        case .unreachable:
            applySocialProbeUnreachable(destination: destination)
            return nil
        }
    }

    private func openRootWithHeldSocialJoin(spaceRef: String) async -> JournalWindowLoadCommand? {
        let sequence = nextActionSequence()
        let preservedDestination = composition.destination
        let preservedState = composition.state
        let wasDisplayingContent = composition.hasDisplayedContent
            && (preservedState == .loaded || preservedState == .loading || preservedState == .linkDown)
        let fallbackDestination = wasDisplayingContent ? preservedDestination : .root
        guard routeAuthority() else {
            composition.revokeRoute()
            return nil
        }
        let resolved = await resolveHomeBase()
        guard !Task.isCancelled, actionSequence == sequence else { return nil }
        guard routeAuthority() else {
            composition.revokeRoute()
            return nil
        }
        logBaseOutcome(resolved)
        guard case .url(let base) = resolved else {
            let command = composition.open(
                destination: fallbackDestination,
                resolvedBase: .held,
                verdictClass: currentVerdictClass()
            )
            logLoadCommand(command)
            return command
        }

        let probeGeneration = composition.beginSocialProbe(destination: fallbackDestination)
        activeSocialProbeSequence = sequence
        defer {
            if activeSocialProbeSequence == sequence {
                activeSocialProbeSequence = nil
            }
        }
        let result = await probeSocialStatus(base)
        guard !Task.isCancelled, actionSequence == sequence, composition.generation == probeGeneration else {
            return nil
        }
        guard routeAuthority() else {
            composition.revokeRoute()
            return nil
        }

        switch result {
        case .supported:
            if heldSocialJoinStore.load() == spaceRef,
               let joinDestination = SocialJoinLink.destination(forSpaceRef: spaceRef) {
                let command = composition.open(
                    destination: joinDestination,
                    resolvedBase: resolved,
                    verdictClass: currentVerdictClass()
                )
                if command != nil {
                    heldSocialJoinStore.clearIfMatching(spaceRef)
                }
                logLoadCommand(command)
                return command
            }
            let command: JournalWindowLoadCommand?
            if wasDisplayingContent {
                command = composition.restoreAfterNoOpSocialProbe(
                    destination: preservedDestination,
                    previousState: preservedState,
                    resolvedBase: resolved,
                    verdictClass: currentVerdictClass()
                )
            } else {
                command = composition.open(
                    destination: .root,
                    resolvedBase: resolved,
                    verdictClass: currentVerdictClass()
                )
            }
            logLoadCommand(command)
            return command
        case .needsUpdate, .notReady:
            let command: JournalWindowLoadCommand?
            if wasDisplayingContent {
                command = composition.restoreAfterNoOpSocialProbe(
                    destination: preservedDestination,
                    previousState: preservedState,
                    resolvedBase: resolved,
                    verdictClass: currentVerdictClass()
                )
            } else {
                command = composition.open(
                    destination: .root,
                    resolvedBase: resolved,
                    verdictClass: currentVerdictClass()
                )
            }
            logLoadCommand(command)
            return command
        case .unreachable:
            applySocialProbeUnreachable(destination: fallbackDestination)
            return nil
        }
    }

    private func applySocialProbeUnreachable(destination: JournalWindowDestination) {
        if liveVerdict.failureCause != nil {
            _ = composition.open(
                destination: destination,
                resolvedBase: .held,
                verdictClass: currentVerdictClass()
            )
        } else {
            composition.failBeforeLoad(destination: destination)
        }
    }

    private func applySocialJoinRetryFeedback(
        spaceRef: String,
        reason: SocialJoinHeldReason,
        feedback: SocialJoinHeldFeedback,
        deliveryMode: SocialJoinHeldDeliveryMode
    ) {
        let updated = SocialJoinHeldCardState(
            spaceRef: spaceRef,
            reason: reason,
            feedback: feedback,
            deliveryMode: deliveryMode
        )
        composition.updateSocialJoinHeld(updated)
        if let announcement = updated.announcementText {
            announceSocialJoinFeedback(announcement)
        }
    }

    private func nextActionSequence() -> UInt64 {
        actionSequence &+= 1
        activeSocialProbeSequence = nil
        return actionSequence
    }

    func performHonestyRetry() async {
        guard retryEnabled else { return }
        let action = journalConnectionRecoveryAction(for: liveVerdict.failureCause)
        await recover(action)
    }

    func performHonestyRoute(routeRevoked: Bool) {
        switch overlayAction(routeRevoked: routeRevoked) {
        case .openSettings, .connectJournal:
            openSettings()
        case .confirmMark:
            confirmMark()
        case .none, .retry:
            break
        }
    }

    @discardableResult
    func beginDirectLoad(url: URL, baseURL: URL) -> JournalWindowLoadCommand {
        composition.beginDirectLoad(url: url, baseURL: baseURL)
    }

    func beginUserInitiatedNavigation(url: URL, baseURL: URL) -> UInt64 {
        composition.beginUserInitiatedNavigation(url: url, baseURL: baseURL)
    }

    func continueCurrentNavigation(url: URL, baseURL: URL) {
        composition.continueCurrentNavigation(url: url, baseURL: baseURL)
    }

    @discardableResult
    func applySameDocumentNavigation(url: URL, baseURL: URL) -> Bool {
        composition.applySameDocumentNavigation(url: url, baseURL: baseURL)
    }

    func noteMainFrameCommit(committedURL: URL?) {
        Logger.journal.info("journal-window: nav commit generation=\(self.generation, privacy: .public)")
        composition.noteMainFrameCommit(committedURL: committedURL)
    }

    func restoreCommittedDestination() {
        composition.restoreCommittedDestination()
    }

    func handle(_ event: JournalWindowNavigationEvent) {
        Logger.journal.info(
            "journal-window: nav event=\(self.navigationEventName(event), privacy: .public) generation=\(event.generation, privacy: .public)"
        )
        composition.handle(event)
    }

    func handleUnregisteredFailure(isSelfInflictedCancellation: Bool) {
        composition.handleUnregisteredFailure(isSelfInflictedCancellation: isSelfInflictedCancellation)
    }

    private func currentVerdictClass() -> JournalWindowVerdictClass {
        journalWindowVerdictClass(failureCause: liveVerdict.failureCause, axToken: liveVerdict.axToken)
    }

    private func logBaseOutcome(_ resolved: ResolvedHomeBase) {
        switch resolved {
        case .held:
            Logger.journal.info("journal-window: base held")
        case .url(let base):
            logPublicHostPort(of: base, tag: "journal-window: base")
        }
    }

    private func logLoadCommand(_ command: JournalWindowLoadCommand?) {
        guard let command else { return }
        logPublicHostPort(of: command.url.absoluteString, tag: "journal-window: load")
    }

    private func logPublicHostPort(of raw: String, tag: String) {
        let url = URL(string: raw)
        let host = url?.host ?? ""
        let port = url?.port ?? defaultPort(for: url?.scheme)
        Logger.journal.info(
            "\(tag, privacy: .public) host=\(host, privacy: .public) port=\(port, privacy: .public)"
        )
    }

    private func defaultPort(for scheme: String?) -> Int {
        scheme?.lowercased() == "https" ? 443 : 80
    }

    private func navigationEventName(_ event: JournalWindowNavigationEvent) -> String {
        switch event {
        case .started:
            return "started"
        case .committed:
            return "committed"
        case .finished:
            return "finished"
        case .failed(_, let failure):
            switch failure {
            case .selfInflictedCancellation:
                return "failed-cancelled"
            case .other:
                return "failed"
            }
        case .contentProcessTerminated:
            return "process-terminated"
        }
    }
}

internal enum JournalWindowWebViewNavigationActionResult: Equatable {
    case allow
    case download
    case cancel
    case loadInCurrentWindow(JournalWindowLoadCommand)
}

@MainActor
internal struct JournalWindowNavigationBindings {
    private struct Entry {
        let generation: UInt64
        // Measured WebKit behavior: five sequential navigations in one WKWebView reused
        // WKNavigation identities on page-driven loads and webView.load() returns. Terminal
        // release is primary; retaining is the backstop for a registered load WebKit drops
        // without start/failure, with the strictly-older prune bounding the leak.
        let navigation: AnyObject
    }

    private var entries: [ObjectIdentifier: Entry] = [:]

    var count: Int { entries.count }

    mutating func register(_ navigation: AnyObject?, generation: UInt64) {
        pruneEntries(olderThan: generation)
        guard let navigation else { return }
        entries[ObjectIdentifier(navigation)] = Entry(generation: generation, navigation: navigation)
    }

    mutating func bind(_ navigation: AnyObject?, currentGeneration: UInt64) -> UInt64? {
        guard let navigation else { return nil }
        let identifier = ObjectIdentifier(navigation)
        if let entry = entries[identifier] {
            return entry.generation
        }
        pruneEntries(olderThan: currentGeneration)
        entries[identifier] = Entry(generation: currentGeneration, navigation: navigation)
        return currentGeneration
    }

    func generation(for navigation: AnyObject?) -> UInt64? {
        guard let navigation else { return nil }
        return entries[ObjectIdentifier(navigation)]?.generation
    }

    mutating func release(_ navigation: AnyObject?) {
        guard let navigation else { return }
        entries.removeValue(forKey: ObjectIdentifier(navigation))
    }

    mutating func removeAll() {
        entries.removeAll()
    }

    private mutating func pruneEntries(olderThan generation: UInt64) {
        entries = entries.filter { $0.value.generation >= generation }
    }
}

@MainActor
internal final class JournalWindowWebViewSeam {
    private var session: JournalWindowSession
    private var openExternalURL: JournalWindowExternalURLOpener
    private var bindings = JournalWindowNavigationBindings()
    private var lastCommittedDocumentURL: URL?
    private var lastLoadedGeneration: UInt64?
    private var settledSameDocumentGeneration: UInt64?

    var bindingCount: Int { bindings.count }
    var currentBaseURL: URL? { session.currentBaseURL }

    init(
        session: JournalWindowSession,
        openExternalURL: @escaping JournalWindowExternalURLOpener
    ) {
        self.session = session
        self.openExternalURL = openExternalURL
    }

    func update(
        session: JournalWindowSession,
        openExternalURL: @escaping JournalWindowExternalURLOpener
    ) {
        self.session = session
        self.openExternalURL = openExternalURL
    }

    func prepareLoadCommandForUpdate(_ command: JournalWindowLoadCommand?) -> JournalWindowLoadCommand? {
        guard let command,
              lastLoadedGeneration != command.generation
        else {
            return nil
        }
        return command
    }

    func registerAppInitiatedLoad(
        navigation: AnyObject?,
        generation: UInt64,
        command: JournalWindowLoadCommand? = nil
    ) {
        lastLoadedGeneration = generation
        if settledSameDocumentGeneration == generation {
            // `decidePolicyFor` already settled this same-document fragment load synchronously.
            return
        }
        if navigation == nil,
           let command,
           session.state == .loading,
           session.hasDisplayedContent,
           JournalWindowPolicy.isSameDocumentNavigation(from: lastCommittedDocumentURL, to: command.url),
           session.applySameDocumentNavigation(url: command.url, baseURL: command.baseURL) {
            lastCommittedDocumentURL = command.url
            settledSameDocumentGeneration = generation
            bindings.removeAll()
            return
        }
        bindings.register(navigation, generation: generation)
    }

    func decideNavigationAction(
        requestURL: URL?,
        targetFrameIsMainFrame: Bool?,
        targetFrameIsNil: Bool,
        shouldPerformDownload: Bool,
        isUserInitiated: Bool
    ) -> JournalWindowWebViewNavigationActionResult {
        let input = JournalWindowNavigationPolicyInput(
            requestURL: requestURL,
            targetFrameIsMainFrame: targetFrameIsMainFrame,
            targetFrameIsNil: targetFrameIsNil,
            shouldPerformDownload: shouldPerformDownload,
            currentBaseURL: session.currentBaseURL,
            isLinkDown: session.state == .linkDown
        )

        switch JournalWindowPolicy.decideNavigationAction(input) {
        case .allow:
            beginAllowedNavigationIfNeeded(input, isUserInitiated: isUserInitiated)
            return .allow
        case .download:
            return .download
        case .cancel:
            if isUserInitiated && JournalWindowPolicy.actionBlockedByLinkDown(input) {
                session.noteLinkDownInteractionAttempted()
            }
            return .cancel
        case .cancelAndOpenExternal(let url):
            _ = openExternalURL(url)
            return .cancel
        case .cancelAndLoadInWindow(let url):
            return beginLoadInCurrentWindow(url)
        }
    }

    func decideNewWindowNavigationAction(
        requestURL: URL?,
        targetFrameIsMainFrame: Bool?,
        targetFrameIsNil: Bool,
        shouldPerformDownload: Bool,
        isUserInitiated: Bool = true
    ) -> JournalWindowWebViewNavigationActionResult {
        let input = JournalWindowNavigationPolicyInput(
            requestURL: requestURL,
            targetFrameIsMainFrame: targetFrameIsMainFrame,
            targetFrameIsNil: targetFrameIsNil,
            shouldPerformDownload: shouldPerformDownload,
            currentBaseURL: session.currentBaseURL,
            isLinkDown: session.state == .linkDown
        )

        switch JournalWindowPolicy.decideNavigationAction(input) {
        case .allow:
            return .allow
        case .download:
            return .download
        case .cancel:
            if isUserInitiated && JournalWindowPolicy.actionBlockedByLinkDown(input) {
                session.noteLinkDownInteractionAttempted()
            }
            return .cancel
        case .cancelAndOpenExternal(let url):
            _ = openExternalURL(url)
            return .cancel
        case .cancelAndLoadInWindow(let url):
            return beginLoadInCurrentWindow(url)
        }
    }

    func decideNavigationResponse(
        canShowMIMEType: Bool,
        responseURL: URL?,
        contentDisposition: String? = nil,
        isForMainFrame: Bool = true
    ) -> JournalWindowNavigationResponseDecision {
        let isLinkDown = session.state == .linkDown
        let decision = JournalWindowPolicy.decideNavigationResponse(
            canShowMIMEType: canShowMIMEType,
            responseURL: responseURL,
            contentDisposition: contentDisposition,
            currentBaseURL: session.currentBaseURL,
            isLinkDown: isLinkDown
        )
        if decision == .cancel,
           isLinkDown,
           (!canShowMIMEType || JournalWindowPolicy.isAttachmentContentDisposition(contentDisposition)),
           JournalWindowPolicy.isJournalDownloadURL(responseURL, currentBaseURL: session.currentBaseURL) {
            session.noteLinkDownInteractionAttempted()
        }
        if decision == .download, isForMainFrame {
            session.restoreCommittedDestination()
        }
        return decision
    }

    func didStartProvisionalNavigation(_ navigation: AnyObject?) {
        guard let generation = bindings.bind(navigation, currentGeneration: session.generation) else { return }
        session.handle(.started(generation: generation))
    }

    func didCommit(navigation: AnyObject?, committedDocumentURL: URL?) {
        lastCommittedDocumentURL = committedDocumentURL
        session.noteMainFrameCommit(committedURL: committedDocumentURL)
        guard let generation = bindings.generation(for: navigation) else { return }
        session.handle(.committed(generation: generation))
    }

    func didFinish(navigation: AnyObject?) {
        let generation = bindings.generation(for: navigation)
        if let generation {
            session.handle(.finished(generation: generation))
        }
        bindings.release(navigation)
    }

    func didFail(navigation: AnyObject?, isSelfInflictedCancellation: Bool) {
        let error: Error
        if isSelfInflictedCancellation {
            error = NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)
        } else {
            error = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)
        }
        didFail(navigation: navigation, error: error)
    }

    func didFail(navigation: AnyObject?, error: Error) {
        let isSelfInflictedCancellation = JournalWindowPolicy.isSelfInflictedCancellation(error)
        Logger.journal.error(
            "journal-window: fail error=\(error.localizedDescription, privacy: .public) generation=\(self.session.generation, privacy: .public)"
        )
        let generation = bindings.generation(for: navigation)
        if let generation {
            let failure: JournalWindowNavigationFailure = isSelfInflictedCancellation
                ? .selfInflictedCancellation
                : .other
            session.handle(.failed(generation: generation, failure: failure))
            bindings.release(navigation)
            return
        }
        if bindingCount == 0 {
            session.handleUnregisteredFailure(isSelfInflictedCancellation: isSelfInflictedCancellation)
        }
    }

    func contentProcessTerminated() {
        // Recovery comes from retry's generation bump plus the strictly-older prune; this
        // is deliberately not another terminal cleanup path.
        session.handle(.contentProcessTerminated(generation: session.generation))
    }

    func tearDown() {
        bindings.removeAll()
        settledSameDocumentGeneration = nil
    }

    private func beginAllowedNavigationIfNeeded(
        _ input: JournalWindowNavigationPolicyInput,
        isUserInitiated: Bool
    ) {
        guard input.targetFrameIsMainFrame != false,
              let url = input.requestURL
        else {
            return
        }
        guard let baseURL = session.currentBaseURL else { return }
        if JournalWindowPolicy.isSameDocumentNavigation(from: lastCommittedDocumentURL, to: url) {
            // WebKit sends no terminal callback for same-document fragment changes.
            let settledLoading = session.applySameDocumentNavigation(url: url, baseURL: baseURL)
            if settledLoading {
                lastCommittedDocumentURL = url
                settledSameDocumentGeneration = session.generation
                bindings.removeAll()
            } else if session.state != .loading {
                lastCommittedDocumentURL = url
            }
            return
        }
        if isUserInitiated {
            _ = session.beginUserInitiatedNavigation(url: url, baseURL: baseURL)
        } else {
            session.continueCurrentNavigation(url: url, baseURL: baseURL)
        }
    }

    private func beginLoadInCurrentWindow(_ url: URL) -> JournalWindowWebViewNavigationActionResult {
        guard let baseURL = session.currentBaseURL else { return .cancel }
        let command = session.beginDirectLoad(url: url, baseURL: baseURL)
        return .loadInCurrentWindow(command)
    }
}

internal struct JournalWindowOrigin: Sendable, Equatable {
    let scheme: String
    let host: String
    let port: Int

    init?(url: URL) {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host(percentEncoded: false)?.lowercased()
        else {
            return nil
        }

        self.scheme = scheme
        self.host = host
        self.port = url.port ?? (scheme == "https" ? 443 : 80)
    }

    /// Parses the embedded origin of a `blob:` URL (for example `blob:http://127.0.0.1:5015/<uuid>`).
    /// Returns nil for non-blob URLs, opaque origins (`blob:null/...`), nested blobs, or URLs with userinfo.
    init?(blobURL url: URL) {
        guard url.scheme?.lowercased() == "blob" else { return nil }
        let raw = url.absoluteString
        guard raw.count > 5 else { return nil }
        var innerRaw = String(raw.dropFirst(5))
        // Foundation's RFC 3986 fallback percent-encodes `:` and `[`/`]` when a
        // blob URL embeds an IPv6 literal (for example `blob:http%3A//%5B::1%5D:54321/...`).
        // Decode only the scheme colon and IPv6 host brackets inside the authority,
        // never `@` or `/`, so percent-encoded userinfo cannot smuggle past the check.
        let lowered = innerRaw.lowercased()
        for (encodedPrefix, decodedPrefix) in [
            ("http%3a//%5b", "http://["),
            ("https%3a//%5b", "https://["),
            ("http://%5b", "http://["),
            ("https://%5b", "https://["),
        ] {
            if lowered.hasPrefix(encodedPrefix) {
                let tail = String(innerRaw.dropFirst(encodedPrefix.count))
                let authorityEnd = tail.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? tail.endIndex
                if let close = tail.range(of: "%5d", options: .caseInsensitive, range: tail.startIndex..<authorityEnd) {
                    var fixedTail = tail
                    fixedTail.replaceSubrange(close, with: "]")
                    innerRaw = decodedPrefix + fixedTail
                }
                break
            }
        }
        guard let innerURL = URL(string: innerRaw),
              innerURL.user == nil,
              innerURL.password == nil
        else {
            return nil
        }
        self.init(url: innerURL)
    }
}

internal enum JournalWindowNavigationDecision: Sendable, Equatable {
    case allow
    case download
    case cancel
    case cancelAndOpenExternal(URL)
    case cancelAndLoadInWindow(URL)
}

internal enum JournalWindowNavigationResponseDecision: Sendable, Equatable {
    case allow
    case download
    case cancel
}

internal struct JournalWindowNavigationPolicyInput: Sendable, Equatable {
    let requestURL: URL?
    let targetFrameIsMainFrame: Bool?
    let targetFrameIsNil: Bool
    let shouldPerformDownload: Bool
    let currentBaseURL: URL?
    let isLinkDown: Bool

    init(
        requestURL: URL?,
        targetFrameIsMainFrame: Bool?,
        targetFrameIsNil: Bool,
        shouldPerformDownload: Bool,
        currentBaseURL: URL?,
        isLinkDown: Bool = false
    ) {
        self.requestURL = requestURL
        self.targetFrameIsMainFrame = targetFrameIsMainFrame
        self.targetFrameIsNil = targetFrameIsNil
        self.shouldPerformDownload = shouldPerformDownload
        self.currentBaseURL = currentBaseURL
        self.isLinkDown = isLinkDown
    }
}

internal enum JournalWindowPolicy {
    static func isJournalDownloadURL(_ url: URL?, currentBaseURL: URL?) -> Bool {
        guard let url,
              let baseURL = currentBaseURL,
              let baseOrigin = JournalWindowOrigin(url: baseURL)
        else {
            return false
        }
        if let origin = JournalWindowOrigin(url: url) {
            return origin == baseOrigin
        }
        if let blobOrigin = JournalWindowOrigin(blobURL: url) {
            return blobOrigin == baseOrigin
        }
        return false
    }

    static func isAttachmentContentDisposition(_ headerValue: String?) -> Bool {
        guard let headerValue else { return false }
        let firstToken = headerValue.split(separator: ";", maxSplits: 1).first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return firstToken == "attachment"
    }

    static func decideNavigationAction(_ input: JournalWindowNavigationPolicyInput) -> JournalWindowNavigationDecision {
        guard let url = input.requestURL else {
            return .cancel
        }

        if input.shouldPerformDownload {
            if !input.isLinkDown, isJournalDownloadURL(url, currentBaseURL: input.currentBaseURL) {
                return .download
            }
            return .cancel
        }

        if input.targetFrameIsMainFrame == false {
            return .allow
        }

        if url.scheme?.lowercased() == "blob" {
            // Never show a blob as a page or hand it to an external opener;
            // offer journal-origin blobs as downloads and refuse all others.
            if !input.isLinkDown, isJournalDownloadURL(url, currentBaseURL: input.currentBaseURL) {
                return .download
            }
            return .cancel
        }

        guard let baseURL = input.currentBaseURL,
              let baseOrigin = JournalWindowOrigin(url: baseURL),
              let targetOrigin = JournalWindowOrigin(url: url)
        else {
            return .cancelAndOpenExternal(url)
        }

        let onOrigin = baseOrigin == targetOrigin
        let decision: JournalWindowNavigationDecision
        if input.targetFrameIsNil {
            decision = onOrigin ? .cancelAndLoadInWindow(url) : .cancelAndOpenExternal(url)
        } else {
            decision = onOrigin ? .allow : .cancelAndOpenExternal(url)
        }

        if input.isLinkDown {
            switch decision {
            case .allow, .cancelAndLoadInWindow, .download:
                return .cancel
            case .cancel, .cancelAndOpenExternal:
                return decision
            }
        }

        return decision
    }

    static func actionBlockedByLinkDown(_ input: JournalWindowNavigationPolicyInput) -> Bool {
        guard input.isLinkDown else { return false }
        let liveInput = JournalWindowNavigationPolicyInput(
            requestURL: input.requestURL,
            targetFrameIsMainFrame: input.targetFrameIsMainFrame,
            targetFrameIsNil: input.targetFrameIsNil,
            shouldPerformDownload: input.shouldPerformDownload,
            currentBaseURL: input.currentBaseURL,
            isLinkDown: false
        )
        switch decideNavigationAction(liveInput) {
        case .allow, .download, .cancelAndLoadInWindow:
            return true
        case .cancel, .cancelAndOpenExternal:
            return false
        }
    }

    static func decideNavigationResponse(
        canShowMIMEType: Bool,
        responseURL: URL?,
        contentDisposition: String? = nil,
        currentBaseURL: URL?,
        isLinkDown: Bool = false
    ) -> JournalWindowNavigationResponseDecision {
        let wantsDownload = !canShowMIMEType || isAttachmentContentDisposition(contentDisposition)
        if !wantsDownload {
            return .allow
        }
        if !isLinkDown, isJournalDownloadURL(responseURL, currentBaseURL: currentBaseURL) {
            return .download
        }
        return .cancel
    }

    static func isSameDocumentNavigation(from currentDocumentURL: URL?, to target: URL) -> Bool {
        guard let currentDocumentURL,
              let targetComponents = URLComponents(url: target, resolvingAgainstBaseURL: false),
              targetComponents.percentEncodedFragment != nil,
              let currentComponents = URLComponents(url: currentDocumentURL, resolvingAgainstBaseURL: false),
              let currentOrigin = JournalWindowOrigin(url: currentDocumentURL),
              let targetOrigin = JournalWindowOrigin(url: target),
              currentOrigin == targetOrigin
        else {
            return false
        }

        return currentComponents.percentEncodedPath == targetComponents.percentEncodedPath
            && currentComponents.percentEncodedQuery == targetComponents.percentEncodedQuery
    }

    static func isSelfInflictedCancellation(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled {
            return true
        }
        // WebKitErrorFrameLoadInterruptedByPolicyChange is deprecated; use the stable domain/code pair.
        return nsError.domain == "WebKitErrorDomain" && nsError.code == 102
    }
}

private extension String {
    func trimmingTrailingSlashes() -> String {
        var value = self
        while value.count > 1, value.hasSuffix("/") {
            value.removeLast()
        }
        return value
    }
}
