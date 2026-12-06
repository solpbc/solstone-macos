// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import Sparkle

/// Reads the update feed and post-quantum authorization artifacts once while an update
/// is already waiting to install.
///
/// Sparkle 2 resumes a waiting update without reading the feed again, so it never learns
/// about revocations, quiet offer renewals, or newer releases. Every request uses an
/// ephemeral session, bare same-origin addresses without queries or fragments, no HTTP
/// redirects, and strict HTTP 200 responses.
public enum UpdateFeedProbe {
    public typealias Loader = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public struct WaitingFeedItem: Equatable, Sendable {
        public let shortVersion: String
        public let build: UInt64
        public let buildString: String
        public let relativePath: String
        public let length: UInt64
        public let edSignature: String
        public let eligibleForSystem: Bool
    }

    public enum WaitingAuthDecision: Equatable, Sendable {
        case keepWaiting(renewed: Bool)
        case cancelStaged
        case replaceWith(build: String)
        case transientError
    }

    static let defaultOrigin = URL(string: "https://updates.solstone.app")!

    /// The canonical `scheme://host[:port]` origin Sparkle's patched downloader allows:
    /// the explicit operator feed override when one is set and valid, otherwise the
    /// production update host.
    static func approvedOrigin(feedOverride: String?) -> URL {
        guard
            let feedOverride,
            let url = URL(string: feedOverride),
            let canonical = SPUUpdateAuth.canonicalOriginURL(from: url)
        else {
            return defaultOrigin
        }
        return canonical
    }

    /// The same bare same-origin test the patched Sparkle downloader applies to every
    /// address it contacts (rejects query strings, fragments, userinfo, and disallowed schemes).
    static func isApproved(_ url: URL, origin: URL) -> Bool {
        SPUUpdateAuth.isApprovedBare(url, origin: origin)
    }

    static func request(feedURL: URL, userAgent: String) -> URLRequest {
        var request = URLRequest(url: feedURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.httpShouldHandleCookies = false
        request.setValue(nil, forHTTPHeaderField: "If-None-Match")
        request.setValue(nil, forHTTPHeaderField: "If-Modified-Since")
        request.setValue(nil, forHTTPHeaderField: "Cookie")
        request.setValue(nil, forHTTPHeaderField: "X-Solstone-Update-Origin")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        return request
    }

    /// A loader that refuses non-bare/cross-origin addresses and refuses ALL HTTP redirects.
    static func confinedLoader(origin: URL) -> Loader {
        { request in
            guard let url = request.url, isApproved(url, origin: origin) else {
                throw URLError(.unsupportedURL)
            }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpCookieStorage = nil
            configuration.urlCache = nil
            configuration.httpShouldSetCookies = false
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            let session = URLSession(configuration: configuration)
            defer { session.finishTasksAndInvalidate() }
            return try await session.data(for: request, delegate: RejectAllRedirects())
        }
    }

    /// The newest build in the feed that this Mac could install: a macOS item on the
    /// default channel whose minimum system version this Mac meets, ignoring `<sparkle:deltas>`.
    static func newestEligibleBuild(inAppcast data: Data, systemVersion: String) -> String? {
        let parser = XMLParser(data: data)
        let reader = AppcastItemReader()
        parser.delegate = reader
        guard parser.parse() else { return nil }

        let comparator = SUStandardVersionComparator.default
        var newest: String?
        for item in reader.items {
            guard let build = item.build, !build.isEmpty, item.channel == nil else { continue }
            if let os = item.os, os != "macos" { continue }
            if let minimum = item.minimumSystemVersion, !minimum.isEmpty,
               comparator.compareVersion(minimum, toVersion: systemVersion) == .orderedDescending {
                continue
            }
            if let current = newest, comparator.compareVersion(build, toVersion: current) != .orderedDescending {
                continue
            }
            newest = build
        }
        return newest
    }

    /// Selects the unfiltered default-channel macOS top item strictly ordered by `(semver, build)`,
    /// rejecting duplicate `sparkle:version` entries and requiring raw `sparkle:shortVersionString`.
    static func topDefaultChannelItem(
        inAppcast data: Data,
        origin: URL,
        systemVersion: String
    ) -> WaitingFeedItem? {
        let parser = XMLParser(data: data)
        let reader = AppcastItemReader()
        parser.delegate = reader
        guard parser.parse() else { return nil }

        let comparator = SUStandardVersionComparator.default
        var seenBuilds = Set<UInt64>()
        var best: WaitingFeedItem?

        for raw in reader.items {
            guard raw.channel == nil else { continue }
            if let os = raw.os, os != "macos" { continue }
            guard let buildStr = raw.build else { return nil }
            var parsedBuild: UInt64 = 0
            guard SPUUpdateAuth.parseStrictBuildNumber(buildStr, outBuild: &parsedBuild) else { return nil }
            guard seenBuilds.insert(parsedBuild).inserted else { return nil }

            guard
                let shortVer = raw.shortVersion, !shortVer.isEmpty,
                let urlStr = raw.enclosureURL, let url = URL(string: urlStr),
                url.pathExtension.lowercased() == "dmg",
                let relPath = SPUUpdateAuth.relativePath(for: url, origin: origin),
                let lenStr = raw.length, let length = UInt64(lenStr),
                length > 0, length <= SPUUpdateAuth.maxDMGBytes(),
                let edSig = raw.edSignature, !edSig.isEmpty
            else {
                return nil
            }
            var valid: ObjCBool = false
            _ = SPUUpdateAuth.compareShortVersion(shortVer, build: parsedBuild, toShortVersion: shortVer, build: parsedBuild, valid: &valid)
            guard valid.boolValue else { return nil }

            let eligible: Bool
            if let minimum = raw.minimumSystemVersion, !minimum.isEmpty,
               comparator.compareVersion(minimum, toVersion: systemVersion) == .orderedDescending {
                eligible = false
            } else {
                eligible = true
            }

            let candidate = WaitingFeedItem(
                shortVersion: shortVer,
                build: parsedBuild,
                buildString: buildStr,
                relativePath: relPath,
                length: length,
                edSignature: edSig,
                eligibleForSystem: eligible
            )
            if let current = best {
                var cmpValid: ObjCBool = false
                let cmp = SPUUpdateAuth.compareShortVersion(
                    current.shortVersion, build: current.build,
                    toShortVersion: candidate.shortVersion, build: candidate.build,
                    valid: &cmpValid
                )
                guard cmpValid.boolValue else { return nil }
                if cmp == .orderedAscending {
                    best = candidate
                }
            } else {
                best = candidate
            }
        }
        return best
    }

    /// Trust-before-offer refresh for a waiting update:
    /// 1. Fetch & commit `trust.cbor` immediately (revocations take effect even if `offer.cose` fails).
    /// 2. Fetch `offer.cose` (<= 128 KiB) and `appcast.xml`.
    /// 3. Supersede on a newer eligible authorized release, adopt a quiet renewal (`S' > S`)
    ///    without re-downloading, or cancel the waiting update if revoked/expired without renewal.
    static func refreshWaitingUpdate(
        product: String,
        feedURL: URL,
        origin: URL,
        userAgent: String,
        loader: Loader,
        waitingVersion: String,
        waitingBuildString: String,
        waitingOfferSHA256: String?,
        installedShortVersion: String,
        installedBuild: UInt64,
        userStateDirectory: String,
        systemStateDirectory: String?,
        targetUID: UInt32,
        targetGID: UInt32,
        nowUnix: UInt64,
        systemVersion: String
    ) async -> WaitingAuthDecision {
        guard isApproved(feedURL, origin: origin) else { return .transientError }
        guard
            let trustURL = URL(string: "/solstone/update-auth/v1/trust.cbor", relativeTo: origin)?.absoluteURL,
            let offerURL = URL(string: "/solstone/update-auth/v1/\(product)/release/offer.cose", relativeTo: origin)?.absoluteURL,
            isApproved(trustURL, origin: origin),
            isApproved(offerURL, origin: origin)
        else {
            return .transientError
        }

        // Step 1: Fetch and immediately commit trust.cbor (trust-before-offer).
        var trustCommitted = false
        if let trustData = await fetchExact200(url: trustURL, maxBytes: Int(SPUUpdateAuth.maxBundleBytes()), userAgent: userAgent, loader: loader) {
            do {
                try SPUUpdateAuth.commitTrustBundle(
                    trustData,
                    userStateDirectory: userStateDirectory,
                    systemStateDirectory: systemStateDirectory,
                    targetUID: targetUID,
                    targetGID: targetGID,
                    nowUnix: nowUnix
                )
                trustCommitted = true
            } catch {
                // Keep evaluating already-persisted state below; if policy expired locally, cancel.
            }
        }

        // Step 2: Fetch offer.cose (<= 128 KiB) and appcast.xml.
        let offerData = await fetchExact200(url: offerURL, maxBytes: Int(SPUUpdateAuth.maxOfferBytes()), userAgent: userAgent, loader: loader)
        let appcastData = await fetchExact200(url: feedURL, maxBytes: 2 * 1024 * 1024, userAgent: userAgent, loader: loader)

        var waitingBuild: UInt64 = 0
        let hasWaitingBuild = SPUUpdateAuth.parseStrictBuildNumber(waitingBuildString, outBuild: &waitingBuild)

        if let offerData, let appcastData,
           let top = topDefaultChannelItem(inAppcast: appcastData, origin: origin, systemVersion: systemVersion) {
            if hasWaitingBuild {
                var cmpValid: ObjCBool = false
                let cmp = SPUUpdateAuth.compareShortVersion(
                    waitingVersion, build: waitingBuild,
                    toShortVersion: top.shortVersion, build: top.build,
                    valid: &cmpValid
                )
                if cmpValid.boolValue && cmp == .orderedAscending && top.eligibleForSystem {
                    if (try? SPUUpdateAuth.evaluateOffer(
                        offerData,
                        product: product,
                        appcastShortVersion: top.shortVersion,
                        appcastBuild: top.build,
                        enclosureRelativePath: top.relativePath,
                        expectedLength: top.length,
                        installedShortVersion: installedShortVersion,
                        installedBuild: installedBuild,
                        mode: .updateStrictlyNewer,
                        persistOnMatch: false,
                        userStateDirectory: userStateDirectory,
                        systemStateDirectory: systemStateDirectory,
                        targetUID: targetUID,
                        targetGID: targetGID,
                        nowUnix: nowUnix
                    )) != nil {
                        return .replaceWith(build: top.buildString)
                    }
                } else if cmpValid.boolValue && cmp == .orderedSame {
                    // Attempt quiet renewal (S' > S for identical target SHA-256).
                    do {
                        _ = try SPUUpdateAuth.evaluateOffer(
                            offerData,
                            product: product,
                            appcastShortVersion: top.shortVersion,
                            appcastBuild: top.build,
                            enclosureRelativePath: top.relativePath,
                            expectedLength: top.length,
                            installedShortVersion: installedShortVersion,
                            installedBuild: installedBuild,
                            mode: .updateStrictlyNewer,
                            persistOnMatch: true,
                            userStateDirectory: userStateDirectory,
                            systemStateDirectory: systemStateDirectory,
                            targetUID: targetUID,
                            targetGID: targetGID,
                            nowUnix: nowUnix
                        )
                        return .keepWaiting(renewed: true)
                    } catch let err as NSError {
                        if err.domain == SUSparkleErrorDomain && err.code == Int(SUError.updateAuthFeedLagError.rawValue) {
                            return checkCachedStagedValidity(
                                product: product,
                                waitingVersion: waitingVersion,
                                waitingBuild: waitingBuild,
                                hasWaitingBuild: hasWaitingBuild,
                                waitingOfferSHA256: waitingOfferSHA256,
                                installedShortVersion: installedShortVersion,
                                installedBuild: installedBuild,
                                fallbackRelPath: top.relativePath,
                                fallbackLength: top.length,
                                userStateDirectory: userStateDirectory,
                                systemStateDirectory: systemStateDirectory,
                                targetUID: targetUID,
                                targetGID: targetGID,
                                nowUnix: nowUnix
                            )
                        }
                        // Explicit revocation / expiry / conflict at same coordinate -> cancel waiting update.
                        if isRevocationOrExpiry(err) {
                            return .cancelStaged
                        }
                    }
                }
            }
        }

        // If trust.cbor was updated (e.g. revoking a leaf) even though offer.cose failed (404/network),
        // re-verify the cached waiting offer against the freshly committed trust.cbor right now.
        if let waitingOfferSHA256, waitingOfferSHA256.count == 64, hasWaitingBuild {
            let validity = checkCachedStagedOfferUnrevoked(
                product: product,
                waitingVersion: waitingVersion,
                waitingBuild: waitingBuild,
                waitingOfferSHA256: waitingOfferSHA256,
                installedShortVersion: installedShortVersion,
                installedBuild: installedBuild,
                userStateDirectory: userStateDirectory,
                systemStateDirectory: systemStateDirectory,
                targetUID: targetUID,
                targetGID: targetGID,
                nowUnix: nowUnix
            )
            if validity == .cancelStaged {
                return .cancelStaged
            }
            if trustCommitted && offerData == nil {
                return .transientError
            }
        }

        return .transientError
    }

    private static func checkCachedStagedValidity(
        product: String,
        waitingVersion: String,
        waitingBuild: UInt64,
        hasWaitingBuild: Bool,
        waitingOfferSHA256: String?,
        installedShortVersion: String,
        installedBuild: UInt64,
        fallbackRelPath: String,
        fallbackLength: UInt64,
        userStateDirectory: String,
        systemStateDirectory: String?,
        targetUID: UInt32,
        targetGID: UInt32,
        nowUnix: UInt64
    ) -> WaitingAuthDecision {
        guard hasWaitingBuild, let waitingOfferSHA256, waitingOfferSHA256.count == 64 else {
            return .keepWaiting(renewed: false)
        }
        var outOffer: NSData?
        guard (try? SPUUpdateAuth.loadStagedArtifacts(
            forProduct: product,
            offerSHA256Hex: waitingOfferSHA256,
            userStateDirectory: userStateDirectory,
            systemStateDirectory: systemStateDirectory,
            outTrustBundle: nil,
            outOffer: &outOffer
        )) != nil, let offer = outOffer as Data? else {
            return .keepWaiting(renewed: false)
        }
        do {
            _ = try SPUUpdateAuth.evaluateOffer(
                offer,
                product: product,
                appcastShortVersion: waitingVersion,
                appcastBuild: waitingBuild,
                enclosureRelativePath: fallbackRelPath,
                expectedLength: fallbackLength,
                installedShortVersion: installedShortVersion,
                installedBuild: installedBuild,
                mode: .updateStrictlyNewer,
                persistOnMatch: false,
                userStateDirectory: userStateDirectory,
                systemStateDirectory: systemStateDirectory,
                targetUID: targetUID,
                targetGID: targetGID,
                nowUnix: nowUnix
            )
            return .keepWaiting(renewed: false)
        } catch let err as NSError {
            return isRevocationOrExpiry(err) ? .cancelStaged : .keepWaiting(renewed: false)
        }
    }

    private static func checkCachedStagedOfferUnrevoked(
        product: String,
        waitingVersion: String,
        waitingBuild: UInt64,
        waitingOfferSHA256: String,
        installedShortVersion: String,
        installedBuild: UInt64,
        userStateDirectory: String,
        systemStateDirectory: String?,
        targetUID: UInt32,
        targetGID: UInt32,
        nowUnix: UInt64
    ) -> WaitingAuthDecision {
        var outOffer: NSData?
        guard (try? SPUUpdateAuth.loadStagedArtifacts(
            forProduct: product,
            offerSHA256Hex: waitingOfferSHA256,
            userStateDirectory: userStateDirectory,
            systemStateDirectory: systemStateDirectory,
            outTrustBundle: nil,
            outOffer: &outOffer
        )) != nil, let offer = outOffer as Data? else {
            return .transientError
        }
        let canonicalPath: String
        if product == "solstone-macos" {
            canonicalPath = "solstone-macos/releases/v\(waitingVersion)/solstone-\(waitingVersion).dmg"
        } else {
            canonicalPath = "journal-macos/releases/v\(waitingVersion)/build-\(waitingBuild)/journal-\(waitingVersion)-build-\(waitingBuild).dmg"
        }
        do {
            // Evaluate cryptographic validity/revocation/expiry (checked before target length match in update-auth).
            _ = try SPUUpdateAuth.evaluateOffer(
                offer,
                product: product,
                appcastShortVersion: waitingVersion,
                appcastBuild: waitingBuild,
                enclosureRelativePath: canonicalPath,
                expectedLength: 1,
                installedShortVersion: installedShortVersion,
                installedBuild: installedBuild,
                mode: .updateStrictlyNewer,
                persistOnMatch: false,
                userStateDirectory: userStateDirectory,
                systemStateDirectory: systemStateDirectory,
                targetUID: targetUID,
                targetGID: targetGID,
                nowUnix: nowUnix
            )
            return .keepWaiting(renewed: false)
        } catch let err as NSError {
            return isRevocationOrExpiry(err) ? .cancelStaged : .transientError
        }
    }

    private static func isRevocationOrExpiry(_ err: NSError) -> Bool {
        guard err.domain == SUSparkleErrorDomain,
              let status = err.userInfo[SPUUpdateAuthStatusKey] as? Int
        else {
            return false
        }
        // Matches solpbc_auth_status_t: POLICY_EXPIRED(8), SIGNER_REVOKED(12), SIGNER_UNKNOWN(13),
        // SIGNER_SCOPE(14), OFFER_EXPIRED(15), OFFER_CONFLICT(19).
        return status == 8 || status == 12 || status == 13 || status == 14 || status == 15 || status == 19
    }

    private static func fetchExact200(
        url: URL,
        maxBytes: Int,
        userAgent: String,
        loader: Loader
    ) async -> Data? {
        let req = request(feedURL: url, userAgent: userAgent)
        guard let (data, response) = try? await loader(req),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              !data.isEmpty,
              data.count <= maxBytes
        else {
            return nil
        }
        return data
    }

    static func isNewer(_ build: String, than other: String) -> Bool {
        SUStandardVersionComparator.default.compareVersion(build, toVersion: other) == .orderedDescending
    }

    static var systemVersion: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }
}

private final class RejectAllRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

private final class AppcastItemReader: NSObject, XMLParserDelegate {
    struct Item {
        var build: String?
        var shortVersion: String?
        var minimumSystemVersion: String?
        var channel: String?
        var os: String?
        var enclosureURL: String?
        var length: String?
        var edSignature: String?
    }

    private(set) var items: [Item] = []
    private var current: Item?
    private var insideDeltasDepth = 0
    private var text = ""

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let name = qName ?? elementName
        text = ""
        if name == "sparkle:deltas" || name.hasSuffix(":deltas") {
            insideDeltasDepth += 1
            return
        }
        guard insideDeltasDepth == 0 else { return }

        switch name {
        case "item":
            current = Item()
        case "enclosure":
            if current?.build == nil, let build = attributeDict["sparkle:version"] {
                current?.build = build
            }
            if current?.shortVersion == nil, let sv = attributeDict["sparkle:shortVersionString"] {
                current?.shortVersion = sv
            }
            current?.os = attributeDict["sparkle:os"]
            current?.enclosureURL = attributeDict["url"]
            current?.length = attributeDict["length"]
            current?.edSignature = attributeDict["sparkle:edSignature"]
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard insideDeltasDepth == 0 else { return }
        text += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let name = qName ?? elementName
        if name == "sparkle:deltas" || name.hasSuffix(":deltas") {
            insideDeltasDepth = max(0, insideDeltasDepth - 1)
            text = ""
            return
        }
        guard insideDeltasDepth == 0 else {
            text = ""
            return
        }

        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "item":
            if let current { items.append(current) }
            current = nil
        case "sparkle:version":
            if !value.isEmpty { current?.build = value }
        case "sparkle:shortVersionString":
            if !value.isEmpty { current?.shortVersion = value }
        case "sparkle:minimumSystemVersion":
            current?.minimumSystemVersion = value
        case "sparkle:channel":
            current?.channel = value
        default:
            break
        }
        text = ""
    }
}
