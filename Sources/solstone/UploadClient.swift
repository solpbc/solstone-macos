// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import CryptoKit
import os
import SolstoneCore

private struct ObsidianVaultList: Decodable {
    let vaults: [ObsidianJournalVault]
}

/// File info returned by the server for a segment
struct ServerFileInfo: Sendable {
    let name: String           // Simplified name, e.g., "audio.m4a"
    let submittedName: String  // Original filename as uploaded
    let sha256: String
    let size: UInt64
    let status: IngestProtocolV3.Custody
}

/// Result of an upload attempt
enum UploadResult: Sendable {
    case success(UploadSuccessInfo)
    case failure(Error)
}

struct UploadSuccessInfo: Sendable, Equatable {
    let response: IngestProtocolV3.UploadResponse
    var status: IngestProtocolV3.UploadStatus { response.status }
    var storedSegmentKey: String { response.storedSegmentKey }
}

/// Upload errors
public enum UploadError: Error, LocalizedError, Equatable {
    case invalidURL
    case noFiles
    case invalidRequest
    case preparationFailed
    case invalidResponse
    case serverError(IngestServerError)

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return MacStrings.macos_app_invalidjournaladdress()
        case .noFiles:
            return MacStrings.macos_uploadclient_nofilestoupload()
        case .invalidRequest:
            return MacStrings.macos_uploadclient_uploadexceedsjournallimits()
        case .preparationFailed:
            return MacStrings.macos_uploadclient_couldntpreparefilesforupload()
        case .invalidResponse:
            return MacStrings.macos_uploadclient_invalidjournalresponse()
        case .serverError(let serverError):
            return MacStrings.macos_uploadclient_journalerror("\(serverError.statusCode)")
        }
    }
}

/// Stateless networking client for uploads
/// All methods are thread-safe and can be called from any actor
public struct UploadClient: Sendable, SharedSourceTransport, JournalDiscoveryCatalogTransport, TilePinsTransport {
    private let capabilityRead: (@Sendable (String) async throws -> [String])?
    private let session: URLSession
    internal let transferActivity: TransferActivityTracker?

    /// Ingest runs long requests, so it keeps its own pool rather than sharing
    /// the bounded loopback one — but it declares its share of the door's
    /// per-carrier stream budget instead of taking the platform default.
    public static func defaultSessionConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 300  // 5 min for large files
        // Keep Foundation's seven-day resource budget. Progressing uploads may
        // need more than ten minutes; the five-minute idle timeout still applies.
        config.httpMaximumConnectionsPerHost = BoundedLoopbackClient.uploadConnectionsPerHost
        return config
    }

    public init(
        sessionConfiguration: URLSessionConfiguration? = nil,
        transferActivity: TransferActivityTracker? = nil
    ) {
        capabilityRead = nil
        self.session = URLSession(configuration: sessionConfiguration ?? Self.defaultSessionConfiguration())
        self.transferActivity = transferActivity
    }

    init(
        transferActivity: TransferActivityTracker? = nil,
        capabilityRead: @escaping @Sendable (String) async throws -> [String]
    ) {
        self.capabilityRead = capabilityRead
        self.session = URLSession(configuration: Self.defaultSessionConfiguration())
        self.transferActivity = transferActivity
    }

    static func isLocalNetworkHost(_ host: String) -> Bool {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty else {
            return false
        }

        let normalizedHost = trimmedHost.hasSuffix(".") ? String(trimmedHost.dropLast()) : trimmedHost
        let lowercaseHost = normalizedHost.lowercased()

        if lowercaseHost == "localhost" || lowercaseHost == "::1" {
            return false
        }

        if lowercaseHost.contains(":") {
            if lowercaseHost.hasPrefix("fe80:") {
                return true
            }

            if lowercaseHost.hasPrefix("fc") || lowercaseHost.hasPrefix("fd") {
                return true
            }

            return false
        }

        let parts = lowercaseHost.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count == 4 {
            let octets = parts.compactMap { Int($0) }
            guard octets.count == 4, octets.allSatisfy({ 0...255 ~= $0 }) else {
                return false
            }

            switch (octets[0], octets[1]) {
            case (127, _):
                return false
            case (10, _):
                return true
            case (172, 16...31):
                return true
            case (192, 168):
                return true
            case (169, 254):
                return true
            case (100, 64...127):
                return true  // CGNAT / Tailscale (RFC 6598, 100.64.0.0/10)
            default:
                return false
            }
        }

        if lowercaseHost.hasSuffix(".local") {
            return true
        }

        return !lowercaseHost.contains(".")
    }

    static func errorMessage(for error: URLError, host: String) -> String {
        if isLocalNetworkHost(host) {
            switch error.code {
            case .cannotConnectToHost, .notConnectedToInternet, .networkConnectionLost, .timedOut:
                return MacStrings.macos_uploadclient_cantreachyourjournalatthisaddresscheckthatits()
            default:
                break
            }
        }

        switch error.code {
        case .notConnectedToInternet:
            return MacStrings.macos_uploadclient_nointernetconnection()
        case .cannotFindHost:
            return MacStrings.macos_uploadclient_journalnotfound()
        case .cannotConnectToHost:
            return MacStrings.macos_desktop_shared_app_offlinetitle()
        case .timedOut:
            return MacStrings.macos_uploadclient_connectiontimedout()
        default:
            return classifiedObserverHealthOwnerCopy(.urlErrorCode(error.code.rawValue))
        }
    }

    // MARK: - Protocol v3 reads

    func getSegmentsDay(serverURL: String, day: String, source: String? = nil) async throws -> IngestProtocolV3.SegmentsDay {
        try await get(
            serverURL: serverURL,
            path: IngestProtocolV3.segmentsDayPath(day, source: source),
            as: IngestProtocolV3.SegmentsDay.self
        )
    }

    /// Checks the paired journal's v3 read route. This intentionally has no
    /// bearer credential: linked-device access is authenticated by the tunnel.
    public func testPairedIngestConnection(
        serverURL: String,
        day: String? = nil,
        now: @escaping @Sendable () -> Date = Date.init
    ) async -> String? {
        let targetDay = day ?? IngestDayKey.string(from: now())
        guard let url = URL(string: "\(serverURL)\(IngestProtocolV3.segmentsDayPath(targetDay))") else {
            return MacStrings.macos_upload_invalidurl()
        }
        do {
            _ = try await getSegmentsDay(serverURL: serverURL, day: targetDay)
            return nil
        } catch let error as URLError {
            return Self.errorMessage(for: error, host: url.host ?? "")
        } catch {
            let classification = classifyDayRead(error, day: targetDay)
            switch classification {
            case .journalRejectedDay(let d, let reasonCode):
                return classifiedObserverHealthOwnerCopy(.journalRejectedDay(day: d, reasonCode: reasonCode))
            case .notServing:
                return classifiedObserverHealthOwnerCopy(.journalNotServing)
            case .journalRefused(let reasonCode):
                return classifiedObserverHealthOwnerCopy(.journalRefused(reasonCode: reasonCode))
            case .revoked:
                return classifiedObserverHealthOwnerCopy(.pairingRevoked)
            case .transport, .undecoded, .listingFailed:
                return classifiedObserverHealthOwnerCopy(observerHealthFailureReason(from: error))
            }
        }
    }

    private func get<Response: Decodable>(
        serverURL: String,
        path: String,
        extraHeaders: [String: String] = [:],
        as _: Response.Type
    ) async throws -> Response {
        guard let url = URL(string: "\(serverURL)\(path)") else {
            throw UploadError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(IngestProtocolV3.headerValue, forHTTPHeaderField: IngestProtocolV3.headerName)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (field, value) in extraHeaders {
            request.setValue(value, forHTTPHeaderField: field)
        }
        request.attachLoopbackCapability()

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw UploadError.invalidResponse
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            let (status, reasonCode) = parseIngestErrorBody(data)
            throw UploadError.serverError(IngestServerError(
                statusCode: httpResponse.statusCode,
                reasonCode: reasonCode,
                bodyStatus: status
            ))
        }
        do {
            return try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw UploadError.invalidResponse
        }
    }

    /// What this journal says it understands, from its status over the paired connection.
    /// An older journal lists nothing, which is an answer rather than a failure.
    func journalCapabilities(serverURL: String) async throws -> [String] {
        if let capabilityRead { return try await capabilityRead(serverURL) }
        return try await systemStatus(serverURL: serverURL).capabilities ?? []
    }

    func systemStatus(serverURL: String) async throws -> JournalSystemStatus {
        try await get(serverURL: serverURL, path: IngestProtocolV3.systemStatusPath, as: JournalSystemStatus.self)
    }

    func knownSources(serverURL: String) async throws -> SharedSourceSnapshot {
        try await get(serverURL: serverURL, path: "/app/network/api/sources", as: SharedSourceSnapshot.self)
    }

    func sourcesCatalog(serverURL: String, locale: String) async throws -> JournalDiscoveryCatalog {
        let trimmedLocale = locale.trimmingCharacters(in: .whitespacesAndNewlines)
        let extraHeaders = trimmedLocale.isEmpty ? [:] : ["X-Solstone-Locale": trimmedLocale]
        return try await get(
            serverURL: serverURL,
            path: "/app/sources/api/catalog",
            extraHeaders: extraHeaders,
            as: JournalDiscoveryCatalog.self
        )
    }

    // MARK: tiles on home

    /// The pinned tiles. With the last revision, an unchanged list answers 304 and nothing moves.
    /// A refusal is thrown as the journal's status; the caller never reads it as a revoked pairing.
    func tilePins(serverURL: String, ifNoneMatch revision: String?) async throws -> TilePinsFetch {
        guard let url = URL(string: "\(serverURL)/app/tiles/api/pins") else { throw UploadError.invalidURL }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let revision { request.setValue("\"\(revision)\"", forHTTPHeaderField: "If-None-Match") }
        request.attachLoopbackCapability()
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw UploadError.invalidResponse }
        if http.statusCode == 304 { return .notModified }
        guard (200...299).contains(http.statusCode) else {
            let (status, reason) = parseIngestErrorBody(data)
            throw UploadError.serverError(IngestServerError(statusCode: http.statusCode, reasonCode: reason, bodyStatus: status))
        }
        do {
            return .snapshot(try JSONDecoder().decode(TilePinsSnapshot.self, from: data))
        } catch {
            throw UploadError.invalidResponse
        }
    }

    /// One package blob by its content address, read no further than `maxBytes`.
    func tileBlob(serverURL: String, cid: String, maxBytes: Int) async throws -> Data {
        guard cidIsSafe(cid), let url = URL(string: "\(serverURL)/app/tiles/api/blobs/\(cid)") else {
            throw UploadError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.attachLoopbackCapability()
        let outcome: BoundedLoopbackClient.BoundedStreamOutcome
        do {
            outcome = try await BoundedLoopbackClient.streamBounded(
                request: request,
                session: session,
                maxBytes: maxBytes
            )
        } catch BoundedLoopbackClientError.invalidResponse {
            throw UploadError.invalidResponse
        }
        switch outcome {
        case .oversized(let http, _):
            guard (200...299).contains(http.statusCode) else {
                throw UploadError.serverError(IngestServerError(statusCode: http.statusCode))
            }
            throw UploadError.invalidResponse
        case .complete(let data, let http):
            guard (200...299).contains(http.statusCode) else {
                throw UploadError.serverError(IngestServerError(statusCode: http.statusCode))
            }
            if http.expectedContentLength > Int64(maxBytes) { throw UploadError.invalidResponse }
            return data
        }
    }

    func setTilePinned(serverURL: String, tileID: String, pinned: Bool) async throws {
        guard tileIDIsSafe(tileID), let url = URL(string: "\(serverURL)/app/tiles/api/tiles/\(tileID)/pin") else {
            throw UploadError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["pinned": pinned])
        request.attachLoopbackCapability()
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw UploadError.invalidResponse }
        guard (200...299).contains(http.statusCode) else {
            let (status, reason) = parseIngestErrorBody(data)
            throw UploadError.serverError(IngestServerError(statusCode: http.statusCode, reasonCode: reason, bodyStatus: status))
        }
    }

    func declareSources(_ sources: [SourceDeclaration], serverURL: String) async throws {
        guard let url = URL(string: "\(serverURL)/app/network/api/clients/self/sources") else {
            throw UploadError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(sources)
        request.attachLoopbackCapability()
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw UploadError.invalidResponse }
        guard http.statusCode == 204 else {
            let (status, reason) = parseIngestErrorBody(data)
            throw UploadError.serverError(IngestServerError(statusCode: http.statusCode, reasonCode: reason, bodyStatus: status))
        }
    }

    /// The Obsidian vaults this journal has from other devices. A journal without the
    /// route answers 404, which reads as an empty list.
    func obsidianVaults(serverURL: String) async throws -> [ObsidianJournalVault] {
        do {
            return try await get(serverURL: serverURL, path: IngestProtocolV3.obsidianVaultsPath, as: ObsidianVaultList.self).vaults
        } catch UploadError.serverError(let serverError) where serverError.statusCode == 404 {
            return []
        }
    }

    // MARK: - Upload

    /// Prepares the multipart upload request and staging file once.
    func prepareUpload(
        serverURL: String = "http://127.0.0.1",
        day: String,
        segment: String,
        mediaFiles: [URL],
        metadata: [String: IngestJSONValue]?,
        source: String? = nil,
        boundary: String = UUID().uuidString,
        bodyURL: URL
    ) throws -> PreparedIngestV3Upload {
        guard !mediaFiles.isEmpty else {
            throw UploadError.noFiles
        }
        return try IngestV3UploadRequestBuilder.build(
            baseURL: serverURL,
            day: day,
            segment: segment,
            selectedFiles: mediaFiles,
            meta: metadata,
            source: source,
            boundary: boundary,
            bodyURL: bodyURL
        )
    }

    /// Prepare and send one folder-source item. The source owns its response contract.
    func uploadFolderFile(
        _ file: URL,
        serverURL: String,
        day: String,
        segment: String,
        metadata: [String: IngestJSONValue]?,
        source: String,
        bodyURL: URL,
        isCurrent: @Sendable () async -> Bool,
        classify: (Int, Data) -> FolderSyncAnswer
    ) async -> FolderSyncAnswer {
        await uploadFolderFiles(
            [file], serverURL: serverURL, day: day, segment: segment,
            metadata: metadata, source: source, bodyURL: bodyURL,
            isCurrent: isCurrent, classify: classify
        )
    }

    /// Prepare and send one or more staged files for a folder-backed source (Protocol v3).
    func uploadFolderFiles<Answer>(
        _ files: [URL],
        serverURL: String,
        day: String,
        segment: String,
        metadata: [String: IngestJSONValue]?,
        source: String,
        bodyURL: URL,
        isCurrent: @Sendable () async -> Bool,
        retryAnswer: Answer,
        classify: (Int, Data) -> Answer
    ) async -> Answer {
        guard !files.isEmpty, !Task.isCancelled, await isCurrent() else { return retryAnswer }
        defer { try? FileManager.default.removeItem(at: bodyURL) }
        do {
            let prepared = try prepareUpload(
                serverURL: serverURL, day: day, segment: segment, mediaFiles: files,
                metadata: metadata, source: source, bodyURL: bodyURL
            )
            guard !Task.isCancelled, await isCurrent() else { return retryAnswer }
            let bodyBytes = Self.fileSize(at: prepared.bodyURL)
            let uploadWork: () async throws -> (Data, URLResponse) = {
                try await session.upload(for: prepared.request, fromFile: prepared.bodyURL)
            }
            let (data, response): (Data, URLResponse)
            if let tracker = transferActivity {
                (data, response) = try await tracker.withTransfer(uploadWork)
            } else {
                (data, response) = try await uploadWork()
            }
            guard let httpResponse = response as? HTTPURLResponse else { return retryAnswer }
            if (200...299).contains(httpResponse.statusCode) {
                transferActivity?.recordTransferredBytes(bodyBytes)
            }
            return classify(httpResponse.statusCode, data)
        } catch {
            Logger.upload.info("Folder source upload failed: \(error.localizedDescription, privacy: .public)")
            return retryAnswer
        }
    }

    func uploadFolderFiles(
        _ files: [URL],
        serverURL: String,
        day: String,
        segment: String,
        metadata: [String: IngestJSONValue]?,
        source: String,
        bodyURL: URL,
        isCurrent: @Sendable () async -> Bool,
        classify: (Int, Data) -> FolderSyncAnswer
    ) async -> FolderSyncAnswer {
        await uploadFolderFiles(
            files, serverURL: serverURL, day: day, segment: segment,
            metadata: metadata, source: source, bodyURL: bodyURL,
            isCurrent: isCurrent, retryAnswer: .retry, classify: classify
        )
    }

    func uploadFolderFiles(
        _ files: [URL],
        serverURL: String,
        day: String,
        segment: String,
        metadata: [String: IngestJSONValue]?,
        source: String,
        bodyURL: URL,
        isCurrent: @Sendable () async -> Bool,
        classify: (Int, Data) -> FolderDeliveryAnswer
    ) async -> FolderDeliveryAnswer {
        await uploadFolderFiles(
            files, serverURL: serverURL, day: day, segment: segment,
            metadata: metadata, source: source, bodyURL: bodyURL,
            isCurrent: isCurrent, retryAnswer: .retry, classify: classify
        )
    }

    /// Raw Protocol v3 GET preserving status code, JSON body, and `Retry-After` on non-2xx replies
    /// (used by `/app/devices/ingest/folder/photos/*`, sharing this client's single `URLSession`).
    func folderRawGet(
        serverURL: String,
        path: String,
        additionalHeaders: [String: String] = [:]
    ) async throws -> (data: Data, statusCode: Int, retryAfter: String?) {
        guard let url = URL(string: "\(serverURL)\(path)") else {
            throw UploadError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(IngestProtocolV3.headerValue, forHTTPHeaderField: IngestProtocolV3.headerName)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (header, value) in additionalHeaders {
            request.setValue(value, forHTTPHeaderField: header)
        }
        request.attachLoopbackCapability()
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw UploadError.invalidResponse
        }
        return (data, httpResponse.statusCode, httpResponse.value(forHTTPHeaderField: "Retry-After"))
    }

    /// Raw Protocol v3 JSON POST preserving status code, JSON body, and `Retry-After` on non-2xx replies
    /// (used by `/app/devices/ingest/folder/photos/*`, sharing this client's single `URLSession`).
    func folderRawPostJSON(
        serverURL: String,
        path: String,
        body: Data,
        additionalHeaders: [String: String] = [:]
    ) async throws -> (data: Data, statusCode: Int, retryAfter: String?) {
        guard let url = URL(string: "\(serverURL)\(path)") else {
            throw UploadError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(IngestProtocolV3.headerValue, forHTTPHeaderField: IngestProtocolV3.headerName)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (header, value) in additionalHeaders {
            request.setValue(value, forHTTPHeaderField: header)
        }
        request.httpBody = body
        request.attachLoopbackCapability()
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw UploadError.invalidResponse
        }
        return (data, httpResponse.statusCode, httpResponse.value(forHTTPHeaderField: "Retry-After"))
    }

    /// Prepare and upload one or more staged files via Protocol v3 while preserving non-2xx response
    /// bodies and `Retry-After` headers (required for `source == "photos"` `PixelReceiptAck` replies).
    func uploadFolderFilesRaw(
        _ files: [URL],
        serverURL: String,
        day: String,
        segment: String,
        metadata: [String: IngestJSONValue]?,
        source: String,
        bodyURL: URL,
        isCurrent: @Sendable () async -> Bool
    ) async -> (data: Data, statusCode: Int, retryAfter: String?)? {
        guard !files.isEmpty, !Task.isCancelled, await isCurrent() else { return nil }
        defer { try? FileManager.default.removeItem(at: bodyURL) }
        do {
            let prepared = try prepareUpload(
                serverURL: serverURL,
                day: day,
                segment: segment,
                mediaFiles: files,
                metadata: metadata,
                source: source,
                bodyURL: bodyURL
            )
            guard !Task.isCancelled, await isCurrent() else { return nil }
            let bodyBytes = Self.fileSize(at: prepared.bodyURL)
            let uploadWork: () async throws -> (Data, URLResponse) = {
                try await session.upload(for: prepared.request, fromFile: prepared.bodyURL)
            }
            let (data, response): (Data, URLResponse)
            if let tracker = transferActivity {
                (data, response) = try await tracker.withTransfer(uploadWork)
            } else {
                (data, response) = try await uploadWork()
            }
            guard let httpResponse = response as? HTTPURLResponse else { return nil }
            if (200...299).contains(httpResponse.statusCode) {
                transferActivity?.recordTransferredBytes(bodyBytes)
            }
            return (data, httpResponse.statusCode, httpResponse.value(forHTTPHeaderField: "Retry-After"))
        } catch {
            Logger.upload.info("Folder photo upload failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Raw Protocol v3 GET for folder-source endpoints (`/folder/facets`, `/folder/supported`).
    func folderGet(serverURL: String, path: String) async throws -> Data {
        guard let url = URL(string: "\(serverURL)\(path)") else {
            throw UploadError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(IngestProtocolV3.headerValue, forHTTPHeaderField: IngestProtocolV3.headerName)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.attachLoopbackCapability()
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw UploadError.invalidResponse
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            let (status, reasonCode) = parseIngestErrorBody(data)
            throw UploadError.serverError(IngestServerError(
                statusCode: httpResponse.statusCode,
                reasonCode: reasonCode,
                bodyStatus: status
            ))
        }
        return data
    }

    /// Raw Protocol v3 JSON POST for folder-source endpoints (`/folder/estimate`).
    func folderPostJSON(serverURL: String, path: String, body: Data) async throws -> Data {
        guard let url = URL(string: "\(serverURL)\(path)") else {
            throw UploadError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(IngestProtocolV3.headerValue, forHTTPHeaderField: IngestProtocolV3.headerName)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = body
        request.attachLoopbackCapability()
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw UploadError.invalidResponse
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            let (status, reasonCode) = parseIngestErrorBody(data)
            throw UploadError.serverError(IngestServerError(
                statusCode: httpResponse.statusCode,
                reasonCode: reasonCode,
                bodyStatus: status
            ))
        }
        return data
    }

    /// Uploads an already staged body file and validates the complete response.
    func uploadStaged(
        prepared: PreparedIngestV3Upload
    ) async -> UploadResult {
        do {
            let bodyBytes = Self.fileSize(at: prepared.bodyURL)
            let uploadWork: () async throws -> (Data, URLResponse) = {
                try await session.upload(for: prepared.request, fromFile: prepared.bodyURL)
            }
            let (data, response): (Data, URLResponse)
            if let tracker = transferActivity {
                (data, response) = try await tracker.withTransfer(uploadWork)
            } else {
                (data, response) = try await uploadWork()
            }

            guard let httpResponse = response as? HTTPURLResponse else {
                return .failure(UploadError.invalidResponse)
            }

            Logger.upload.info("Response: HTTP \(httpResponse.statusCode, privacy: .public) bytes=\(data.count, privacy: .public)")

            if (200...299).contains(httpResponse.statusCode) {
                let parsed: IngestProtocolV3.UploadResponse
                do {
                    parsed = try JSONDecoder().decode(IngestProtocolV3.UploadResponse.self, from: data)
                } catch {
                    return .failure(UploadError.invalidResponse)
                }

                guard parsed.validate(
                    stagedFiles: prepared.stagedParts,
                    stagedMeta: prepared.metadata,
                    submittedSegment: prepared.submittedSegment
                ) else {
                    Logger.upload.error("Upload response validation failed against staged parts/meta")
                    let failedDisp = parsed.fileDescriptors.contains { $0.disposition == .receivedNotWritten } ? IngestProtocolV3.UploadFileDisposition.receivedNotWritten : nil
                    return .failure(UploadError.serverError(IngestServerError(
                        statusCode: httpResponse.statusCode,
                        reasonCode: nil,
                        bodyStatus: nil,
                        failedDisposition: failedDisp
                    )))
                }
                transferActivity?.recordTransferredBytes(bodyBytes)
                return .success(UploadSuccessInfo(response: parsed))
            } else {
                let (status, reasonCode) = parseIngestErrorBody(data)
                return .failure(UploadError.serverError(IngestServerError(
                    statusCode: httpResponse.statusCode,
                    reasonCode: reasonCode,
                    bodyStatus: status
                )))
            }
        } catch {
            return .failure(error)
        }
    }

#if SOLSTONE_BROWSER_INTAKE_PREVIEW
    func uploadStaged(prepared: PreparedIngestV3Upload, lease: BrowserUploadLease) async -> UploadResult {
        guard lease.mayStart() else { return .failure(URLError(.cancelled)) }
        var request = prepared.request
        request.httpBodyStream = nil
        guard let bodySize = try? FileManager.default.attributesOfItem(atPath: prepared.bodyURL.path)[.size] as? NSNumber else {
            return .failure(UploadError.invalidRequest)
        }
        request.setValue(bodySize.stringValue, forHTTPHeaderField: "Content-Length")
        let runLeasedUpload: () async -> (Data, URLResponse?, Error?) = {
            await withCheckedContinuation { continuation in
                let delegate = BrowserLeaseUploadDelegate { data, response, error in
                    continuation.resume(returning: (data, response, error))
                }
                let leasedSession = URLSession(
                    configuration: session.configuration,
                    delegate: delegate,
                    delegateQueue: OperationQueue()
                )
                delegate.attach(session: leasedSession)
                // Let Foundation stream the finalized staging file. A custom
                // InputStream subclass does not implement CFNetwork's native stream
                // callbacks. The request/session remain pinned to this lease's route;
                // route changes block new leases, while an explicit owner stop cancels this task.
                let task = leasedSession.uploadTask(with: request, fromFile: prepared.bodyURL)
                lease.onInvalidate { task.cancel() }
                if !lease.mayStart() { task.cancel() }
                #if SOLSTONE_BROWSER_DEVELOPMENT_HOST
                BrowserUploadDispatchTestBarrier.resume(task, lease: lease)
                #else
                task.resume()
                #endif
            }
        }
        let result: (Data, URLResponse?, Error?)
        if let tracker = transferActivity {
            result = await tracker.withTransfer(runLeasedUpload)
        } else {
            result = await runLeasedUpload()
        }

        let (data, response, error) = result
        if let error { return .failure(error) }
        guard lease.isValid() else { return .failure(URLError(.cancelled)) }
        guard let httpResponse = response as? HTTPURLResponse else { return .failure(UploadError.invalidResponse) }

        if (200...299).contains(httpResponse.statusCode) {
            guard let parsed = try? JSONDecoder().decode(IngestProtocolV3.UploadResponse.self, from: data),
                  parsed.validate(
                    stagedFiles: prepared.stagedParts,
                    stagedMeta: prepared.metadata,
                    submittedSegment: prepared.submittedSegment
                  ) else {
                return .failure(UploadError.invalidResponse)
            }
            transferActivity?.recordTransferredBytes(bodySize.int64Value)
            return .success(UploadSuccessInfo(response: parsed))
        }
        let (status, reasonCode) = parseIngestErrorBody(data)
        return .failure(UploadError.serverError(IngestServerError(
            statusCode: httpResponse.statusCode,
            reasonCode: reasonCode,
            bodyStatus: status
        )))
    }
#endif

    /// Upload a segment to the server (convenience wrapper for standalone tests)
    func uploadSegment(
        serverURL: String,
        day: String,
        segment: String,
        mediaFiles: [URL],
        metadata: [String: IngestJSONValue]?,
        boundary: String = UUID().uuidString
    ) async -> UploadResult {
        guard !mediaFiles.isEmpty else {
            return .failure(UploadError.noFiles)
        }

        let fm = FileManager.default
        let fileNames = mediaFiles.map { $0.lastPathComponent }.joined(separator: ", ")
        Logger.upload.info("POST day=\(day, privacy: .public) segment=\(segment, privacy: .public) files=[\(fileNames, privacy: .public)]")
        let tempURL = fm.temporaryDirectory.appendingPathComponent("upload-\(UUID().uuidString).tmp")
        defer { try? fm.removeItem(at: tempURL) }

        do {
            let prepared = try prepareUpload(
                serverURL: serverURL,
                day: day,
                segment: segment,
                mediaFiles: mediaFiles,
                metadata: metadata,
                boundary: boundary,
                bodyURL: tempURL
            )

            let totalSize = try fm.attributesOfItem(atPath: tempURL.path)[.size] as? Int ?? 0
            Logger.upload.info("Total request body: \(totalSize, privacy: .public) bytes")

            return await uploadStaged(prepared: prepared)
        } catch {
            return .failure(error)
        }
    }

    /// Compute SHA256 hash of a file using incremental streaming (no full-file memory load)
    public func sha256(of fileURL: URL) -> String? {
        guard let fileHandle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? fileHandle.close() }

        var hasher = SHA256()
        let chunkSize = 1024 * 1024  // 1 MB chunks
        while true {
            let chunk = fileHandle.readData(ofLength: chunkSize)
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

#if SOLSTONE_BROWSER_INTAKE_PREVIEW
private final class BrowserLeaseUploadDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let completion: @Sendable (Data, URLResponse?, Error?) -> Void
    private let lock = NSLock()
    private static let maximumResponseBytes = 1024 * 1024
    private var responseData = Data()
    private var responseTooLarge = false
    private var response: URLResponse?
    private var session: URLSession?
    private var completed = false

    init(completion: @escaping @Sendable (Data, URLResponse?, Error?) -> Void) {
        self.completion = completion
    }

    func attach(session: URLSession) {
        lock.withLock { self.session = session }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        // Browser custody is authorized for one captured paired route only.
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let accepted = lock.withLock {
            guard !responseTooLarge, data.count <= Self.maximumResponseBytes - responseData.count else {
                responseTooLarge = true
                responseData.removeAll(keepingCapacity: false)
                return false
            }
            responseData.append(data)
            return true
        }
        if !accepted { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let accepted = lock.withLock {
            self.response = response
            if response.expectedContentLength > Int64(Self.maximumResponseBytes) {
                responseTooLarge = true
            }
            return !responseTooLarge
        }
        completionHandler(accepted ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let result = lock.withLock { () -> (Data, URLResponse?, URLSession?, Error?)? in
            guard !completed else { return nil }
            completed = true
            let result = (responseData, response, self.session, responseTooLarge ? UploadError.invalidResponse : error)
            self.session = nil
            return result
        }
        guard let result else { return }
        completion(result.0, result.1, result.3)
        result.2?.finishTasksAndInvalidate()
    }
}
#endif

extension UploadClient {
    /// A nil body reads the paired journal's catalog before the local scan.
    /// The import controller checks its captured pairing and mark on each call.
    func takeoutPhotosExchange(
        port: UInt16,
        body: Data?,
        isCurrent: @Sendable () async -> Bool,
        connection: URLSession = BoundedLoopbackClient.sharedSession
    ) async throws -> (status: Int, data: Data) {
        try await Self.takeoutPhotosExchange(
            port: port,
            body: body,
            isCurrent: isCurrent,
            transferActivity: transferActivity,
            connection: connection
        )
    }

    static func takeoutPhotosExchange(
        port: UInt16,
        body: Data?,
        isCurrent: @Sendable () async -> Bool,
        transferActivity: TransferActivityTracker? = nil,
        connection: URLSession = BoundedLoopbackClient.sharedSession
    ) async throws -> (status: Int, data: Data) {
        try Task.checkCancellation()
        guard port != 0, (body?.count ?? 0) <= 4 * 1024 * 1024,
              await isCurrent() else { throw UploadError.invalidURL }
        let path = body == nil ? "/app/sources/api/catalog" : "/app/devices/takeout-photos"
        guard let url = URL(string: "http://127.0.0.1:\(port)\(path)") else {
            throw UploadError.invalidURL
        }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpMethod = "POST"
            request.setValue(IngestProtocolV3.headerValue, forHTTPHeaderField: IngestProtocolV3.headerName)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        request.attachLoopbackCapability()
        let isDataUpload = Self.isTakeoutUploadBody(body)
        let executeWork: () async throws -> (Data, HTTPURLResponse) = {
            try await BoundedLoopbackClient.execute(
                request: request, session: connection, deadline: .seconds(120), maxBytes: 2 * 1024 * 1024
            )
        }
        let (data, response): (Data, HTTPURLResponse)
        if isDataUpload, let tracker = transferActivity {
            (data, response) = try await tracker.withTransfer(executeWork)
        } else {
            (data, response) = try await executeWork()
        }
        try Task.checkCancellation()
        guard response.url == url, await isCurrent() else { throw UploadError.invalidResponse }
        if isDataUpload, let body, (200...299).contains(response.statusCode) {
            transferActivity?.recordTransferredBytes(Int64(body.count))
        }
        return (response.statusCode, data)
    }

    static func fileSize(at url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// True only when a Takeout Photos POST carries a data-transfer `copy` op
    /// (excluding read-only catalog GETs, status polls, starts, seals, claims, and cancels).
    static func isTakeoutUploadBody(_ body: Data?) -> Bool {
        guard let body,
              let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            return false
        }
        if let action = json["action"] as? [String: Any], (action["op"] as? String) == "copy" {
            return true
        }
        return (json["op"] as? String) == "copy"
    }
}
