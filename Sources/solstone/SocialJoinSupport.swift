// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Darwin
import Foundation
import JournalLocalAccess
import os

/// Durable single-slot store for a held `solstone://social/join` space ref.
/// Kept separate from `solstone://open#...` deep links so normal opens never
/// overwrite or clear a held social invite. Never log the stored space ref.
internal protocol HeldSocialJoinStoring: Sendable {
    func load() -> String?
    @discardableResult
    func save(_ spaceRef: String) -> Bool
    func clear()
    func clearIfMatching(_ spaceRef: String)
}

internal final class FileHeldSocialJoinStore: HeldSocialJoinStoring, @unchecked Sendable {
    private static let maxFileBytes = 8192
    private static let currentVersion = 1

    private struct Record: Codable {
        let version: Int
        let spaceRef: String

        enum CodingKeys: String, CodingKey {
            case version
            case spaceRef = "space_ref"
        }
    }

    private let fileURL: URL
    private let lock = OSAllocatedUnfairLock<Void>(initialState: ())

    init(fileURL: URL = FileHeldSocialJoinStore.defaultFileURL()) {
        self.fileURL = fileURL
    }

    static func defaultFileURL(
        applicationSupportBaseURL: URL = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        )[0]
    ) -> URL {
        applicationSupportBaseURL
            .appendingPathComponent("Solstone", isDirectory: true)
            .appendingPathComponent("held-social-join.json", isDirectory: false)
    }

    func load() -> String? {
        lock.withLock { _ in
            loadUnlocked()
        }
    }

    @discardableResult
    func save(_ spaceRef: String) -> Bool {
        guard SocialJoinLink.isValidSpaceRef(spaceRef) else { return false }
        return lock.withLock { _ in
            saveUnlocked(spaceRef)
        }
    }

    func clear() {
        lock.withLock { _ in
            clearUnlocked()
        }
    }

    func clearIfMatching(_ spaceRef: String) {
        lock.withLock { _ in
            guard loadUnlocked() == spaceRef else { return }
            clearUnlocked()
        }
    }

    private func loadUnlocked() -> String? {
        let fd = fileURL.path.withCString { path in
            Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        var info = stat()
        guard Darwin.fstat(fd, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size > 0,
              info.st_size <= Self.maxFileBytes
        else {
            return nil
        }

        var data = Data()
        data.reserveCapacity(Int(info.st_size))
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress, raw.count)
            }
            if count > 0 {
                if data.count + count > Self.maxFileBytes {
                    return nil
                }
                data.append(buffer, count: count)
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }

        guard let record = try? JSONDecoder().decode(Record.self, from: data),
              record.version == Self.currentVersion,
              SocialJoinLink.isValidSpaceRef(record.spaceRef)
        else {
            return nil
        }
        return record.spaceRef
    }

    private func saveUnlocked(_ spaceRef: String) -> Bool {
        let directory = fileURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            return false
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(Record(version: Self.currentVersion, spaceRef: spaceRef)) else {
            return false
        }

        let tempURL = directory.appendingPathComponent(".held-social-join-\(UUID().uuidString).tmp")
        let fd = tempURL.path.withCString { path in
            Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        }
        guard fd >= 0 else { return false }

        var cleanedUp = false
        let cleanupTemp = {
            guard !cleanedUp else { return }
            cleanedUp = true
            _ = tempURL.path.withCString { Darwin.unlink($0) }
        }

        guard Darwin.fchmod(fd, mode_t(0o600)) == 0 else {
            Darwin.close(fd)
            cleanupTemp()
            return false
        }

        let wroteAll = data.withUnsafeBytes { rawBuffer -> Bool in
            guard let base = rawBuffer.baseAddress else { return false }
            var written = 0
            while written < rawBuffer.count {
                let n = Darwin.write(fd, base.advanced(by: written), rawBuffer.count - written)
                if n > 0 {
                    written += n
                } else if n < 0, errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
        guard wroteAll else {
            Darwin.close(fd)
            cleanupTemp()
            return false
        }

        if Darwin.fcntl(fd, F_FULLFSYNC) != 0 {
            _ = Darwin.fsync(fd)
        }
        guard Darwin.close(fd) == 0 else {
            cleanupTemp()
            return false
        }

        let renamed = tempURL.path.withCString { from in
            fileURL.path.withCString { to in
                Darwin.rename(from, to) == 0
            }
        }
        guard renamed else {
            cleanupTemp()
            return false
        }
        cleanedUp = true

        let dirFD = directory.path.withCString { Darwin.open($0, O_RDONLY | O_CLOEXEC) }
        if dirFD >= 0 {
            if Darwin.fcntl(dirFD, F_FULLFSYNC) != 0 {
                _ = Darwin.fsync(dirFD)
            }
            Darwin.close(dirFD)
        }
        return true
    }

    private func clearUnlocked() {
        _ = fileURL.path.withCString { Darwin.unlink($0) }
    }
}

internal final class InMemoryHeldSocialJoinStore: HeldSocialJoinStoring, @unchecked Sendable {
    private let state: OSAllocatedUnfairLock<String?>

    init(initialSpaceRef: String? = nil) {
        let validated = initialSpaceRef.flatMap { SocialJoinLink.isValidSpaceRef($0) ? $0 : nil }
        self.state = OSAllocatedUnfairLock(initialState: validated)
    }

    func load() -> String? {
        state.withLock { ref in
            guard let ref, SocialJoinLink.isValidSpaceRef(ref) else { return nil }
            return ref
        }
    }

    @discardableResult
    func save(_ spaceRef: String) -> Bool {
        guard SocialJoinLink.isValidSpaceRef(spaceRef) else { return false }
        state.withLock { $0 = spaceRef }
        return true
    }

    func clear() {
        state.withLock { $0 = nil }
    }

    func clearIfMatching(_ spaceRef: String) {
        state.withLock { current in
            if current == spaceRef {
                current = nil
            }
        }
    }
}

internal enum SocialStatusProbeResult: Sendable, Equatable {
    case supported
    case needsUpdate
    case notReady
    case unreachable
}

internal enum SameMacSocialStatusProbeOutcome: Sendable, Equatable {
    case supported
    case needsUpdate
    case notReady
    case unreachable
    case notOwnJournal

    var probeResult: SocialStatusProbeResult {
        switch self {
        case .supported:
            return .supported
        case .needsUpdate:
            return .needsUpdate
        case .notReady:
            return .notReady
        case .unreachable, .notOwnJournal:
            return .unreachable
        }
    }
}

internal enum SocialStatusProbe {
    static let statusPath = "/app/experiences/api/social/status"
    static let defaultDeadline: Duration = .seconds(10)

    static func classify(statusCode: Int, contentType: String?, body: Data) -> SocialStatusProbeResult {
        switch statusCode {
        case 200:
            guard isJSONContentType(contentType),
                  (try? JSONSerialization.jsonObject(with: body)) is [String: Any]
            else {
                return .unreachable
            }
            return .supported
        case 404, 501:
            return .needsUpdate
        case 302:
            return .notReady
        default:
            return .unreachable
        }
    }

    static func probeLoopback(
        baseURL: String,
        session: URLSession = BoundedLoopbackClient.sharedSession,
        deadline: Duration = defaultDeadline
    ) async -> SocialStatusProbeResult {
        guard deadline > .zero,
              let destination = JournalWindowDestination(path: statusPath),
              let command = JournalWindowComposition.composeLoadCommand(
                  base: baseURL,
                  destination: destination,
                  generation: 0
              )
        else {
            return .unreachable
        }

        var request = URLRequest(url: command.url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.attachLoopbackCapability()

        do {
            let (data, response) = try await BoundedLoopbackClient.execute(
                request: request,
                session: session,
                deadline: deadline
            )
            return classify(
                statusCode: response.statusCode,
                contentType: response.value(forHTTPHeaderField: "Content-Type"),
                body: data
            )
        } catch {
            return .unreachable
        }
    }

    static func probeSameMac(
        anchor: JournalLocalAnchor,
        client: JournalLocalHTTPClient = OwnJournalAccess.client
    ) async -> SameMacSocialStatusProbeOutcome {
        var request = URLRequest(url: URL(string: "http://localhost\(statusPath)")!, timeoutInterval: 5)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await client.data(for: request, anchor: anchor)
            guard data.count <= BoundedLoopbackClient.maxResponseBodyBytes,
                  let http = response as? HTTPURLResponse
            else {
                return .unreachable
            }
            switch classify(
                statusCode: http.statusCode,
                contentType: http.value(forHTTPHeaderField: "Content-Type"),
                body: data
            ) {
            case .supported:
                return .supported
            case .needsUpdate:
                return .needsUpdate
            case .notReady:
                return .notReady
            case .unreachable:
                return .unreachable
            }
        } catch JournalLocalHTTPError.notOwnJournal, JournalLocalHTTPError.refused {
            return .notOwnJournal
        } catch {
            return .unreachable
        }
    }

    private static func isJSONContentType(_ raw: String?) -> Bool {
        guard let raw else { return false }
        let mediaType = raw.split(separator: ";", maxSplits: 1).first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return mediaType == "application/json"
    }
}

internal enum SocialJoinHeldReason: Sendable, Equatable {
    case needsUpdate
    case notReady
}

internal enum SocialJoinHeldFeedback: Sendable, Equatable {
    case none
    case checking
    case stillNeedsUpdate
    case stillNotReady
    case unreachable
}

internal enum SocialJoinHeldDeliveryMode: Sendable, Equatable {
    case journalWindow
    case sameMacBrowser
}

internal struct SocialJoinHeldCardState: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    let spaceRef: String
    let reason: SocialJoinHeldReason
    let feedback: SocialJoinHeldFeedback
    let deliveryMode: SocialJoinHeldDeliveryMode

    init(
        spaceRef: String,
        reason: SocialJoinHeldReason,
        feedback: SocialJoinHeldFeedback = .none,
        deliveryMode: SocialJoinHeldDeliveryMode = .journalWindow
    ) {
        self.spaceRef = spaceRef
        self.reason = reason
        self.feedback = feedback
        self.deliveryMode = deliveryMode
    }

    var isProbing: Bool { feedback == .checking }
    var opensInSameMacBrowser: Bool { deliveryMode == .sameMacBrowser }

    var title: String {
        switch reason {
        case .needsUpdate:
            return MacStrings.macos_social_join_needsupdate_title()
        case .notReady:
            return MacStrings.macos_social_join_notready_title()
        }
    }

    var body: String {
        switch reason {
        case .needsUpdate:
            return MacStrings.macos_social_join_needsupdate_body()
        case .notReady:
            return MacStrings.macos_social_join_notready_body()
        }
    }

    var tryAgainTitle: String {
        isProbing
            ? MacStrings.macos_screenshot_checking()
            : MacStrings.macos_desktop_shared_copy_tryagain()
    }

    var openJournalTitle: String {
        MacStrings.macos_desktop_shared_copy_setupopenyourjournal()
    }

    var discardTitle: String {
        MacStrings.macos_social_join_discard()
    }

    var feedbackText: String? {
        switch feedback {
        case .none:
            return nil
        case .checking:
            return MacStrings.macos_screenshot_checking()
        case .stillNeedsUpdate:
            return MacStrings.macos_social_join_feedback_needsupdate()
        case .stillNotReady:
            return MacStrings.macos_social_join_feedback_notready()
        case .unreachable:
            return MacStrings.macos_social_join_feedback_unreachable()
        }
    }

    var announcementText: String? {
        switch feedback {
        case .none, .checking:
            return nil
        case .stillNeedsUpdate, .stillNotReady, .unreachable:
            return feedbackText
        }
    }

    var description: String {
        "SocialJoinHeldCardState(reason: \(reason), feedback: \(feedback), deliveryMode: \(deliveryMode))"
    }

    var debugDescription: String { description }
}
