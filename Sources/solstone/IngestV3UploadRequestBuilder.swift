// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CryptoKit
import Foundation
import SolstonePhotosCore

struct PreparedIngestV3Upload: Sendable {
    var request: URLRequest
    let bodyURL: URL
    let stagedParts: [IngestAcknowledgedFileProof]
    let submittedSegment: String
    let metadata: [String: IngestJSONValue]?
}

struct IngestV3UploadIOHooks {
    let beforeRead: () throws -> Void
    let beforeWrite: () throws -> Void
    let beforeSync: () throws -> Void
    let sync: (FileHandle) throws -> Void
}

/// Builds the v3 multipart request independently from HTTP. The caller owns the
/// returned body file and removes it after URLSession finishes reading it.
struct IngestV3UploadRequestBuilder {
    struct SubmittedFile: Codable, Sendable, Equatable {
        let submitted: String
    }

    private struct Envelope: Codable, Sendable, Equatable {
        let day: String
        let segment: String
        let files: [SubmittedFile]
        let meta: [String: IngestJSONValue]?
        let source: String?

        private enum CodingKeys: String, CodingKey {
            case day, segment, files, meta, source
        }

        init(day: String, segment: String, files: [SubmittedFile], meta: [String: IngestJSONValue]?, source: String? = nil) {
            self.day = day
            self.segment = segment
            self.files = files
            self.meta = meta
            self.source = source
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(day, forKey: .day)
            try container.encode(segment, forKey: .segment)
            try container.encode(files, forKey: .files)
            try container.encodeIfPresent(meta, forKey: .meta)
            try container.encodeIfPresent(source, forKey: .source)
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            day = try container.decode(String.self, forKey: .day)
            segment = try container.decode(String.self, forKey: .segment)
            files = try container.decode([SubmittedFile].self, forKey: .files)
            meta = try container.decodeIfPresent([String: IngestJSONValue].self, forKey: .meta)
            source = try container.decodeIfPresent(String.self, forKey: .source)
        }
    }

    static func build(
        baseURL: String,
        day: String,
        segment: String,
        selectedFiles: [URL],
        meta: [String: IngestJSONValue]?,
        source: String? = nil,
        boundary: String,
        bodyURL: URL,
        ioHooks: IngestV3UploadIOHooks? = nil
    ) throws -> PreparedIngestV3Upload {
        guard !selectedFiles.isEmpty else { throw UploadError.noFiles }
        guard selectedFiles.count <= IngestProtocolV3.maxFiles else { throw UploadError.invalidRequest }
        guard let url = URL(string: "\(baseURL)\(IngestProtocolV3.uploadPath)") else {
            throw UploadError.invalidURL
        }

        let envelope = Envelope(
            day: day,
            segment: segment,
            files: selectedFiles.map { SubmittedFile(submitted: $0.lastPathComponent) },
            meta: meta,
            source: source
        )
        let envelopeData = try JSONEncoder().encode(envelope)
        guard let envelopeString = String(data: envelopeData, encoding: .utf8) else {
            throw UploadError.invalidResponse
        }
        guard envelopeData.count <= IngestProtocolV3.maxPartBytes else {
            throw UploadError.invalidRequest
        }

        var fileBytes = 0
        for file in selectedFiles {
            let filenameBytes = file.lastPathComponent.lengthOfBytes(using: .utf8)
            guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size >= 0 else {
                throw UploadError.preparationFailed
            }
            guard filenameBytes <= IngestProtocolV3.maxFilenameBytes,
                  size <= IngestProtocolV3.maxPartBytes else {
                throw UploadError.invalidRequest
            }
            fileBytes += size
        }
        // The multipart framing itself consumes bytes too, so equality is not safe.
        guard fileBytes + envelopeData.count < IngestProtocolV3.maxConnectionBodyBytes else {
            throw UploadError.invalidRequest
        }

        let fileManager = FileManager.default
        try ioHooks?.beforeWrite()
        guard fileManager.createFile(atPath: bodyURL.path, contents: nil) else { throw UploadError.preparationFailed }
        let bodyHandle = try FileHandle(forWritingTo: bodyURL)
        defer { try? bodyHandle.close() }

        var stagedParts: [IngestAcknowledgedFileProof] = []

        try bodyHandle.writeMultipartField(boundary: boundary, name: "envelope", value: envelopeString, beforeWrite: ioHooks?.beforeWrite)
        for fileURL in selectedFiles {
            let filename = fileURL.lastPathComponent
            let mimeType: String
            if source == TerminalUploadPlanner.source && fileURL.pathExtension == "jsonl" {
                mimeType = "application/jsonl"
            } else if source == "browser" && filename == "browser_pages.jsonl" {
                mimeType = "application/jsonl"
            } else if source == ObsidianWire.source {
                mimeType = "application/jsonl"
            } else if source == FolderSourceWireConstants.source {
                mimeType = FolderSourceWire.mimeType(for: filename)
            } else if source == FolderPhotoWire.photosIngestSource {
                mimeType = FolderPhotoWire.mimeType(forSubmittedFilename: filename)
            } else if source == "screenshots" {
                switch fileURL.pathExtension.lowercased() {
                case "png": mimeType = "image/png"
                case "jpg", "jpeg": mimeType = "image/jpeg"
                case "webp": mimeType = "image/webp"
                default: mimeType = "application/octet-stream"
                }
            } else if filename.hasSuffix("_protected_video.jsonl") {
                mimeType = "application/jsonl"
            } else if fileURL.pathExtension == "mp4" {
                mimeType = "video/mp4"
            } else {
                mimeType = "audio/mp4"
            }
            try bodyHandle.writeMultipartFileHeader(
                boundary: boundary,
                name: "files",
                filename: filename,
                mimeType: mimeType,
                beforeWrite: ioHooks?.beforeWrite
            )

            var hasher = SHA256()
            var partSize: UInt64 = 0
            let sourceHandle = try FileHandle(forReadingFrom: fileURL)
            defer { try? sourceHandle.close() }
            let sourceVersion = IngestLocalFileVersion.read(fileDescriptor: sourceHandle.fileDescriptor)
            while true {
                try ioHooks?.beforeRead()
                let chunk = sourceHandle.readData(ofLength: 1_024 * 1_024)
                if chunk.isEmpty { break }
                hasher.update(data: chunk)
                partSize += UInt64(chunk.count)
                try ioHooks?.beforeWrite()
                try bodyHandle.write(contentsOf: chunk)
            }
            let digest = hasher.finalize()
            let hex = digest.map { String(format: "%02x", $0) }.joined()
            let unchangedSource = sourceVersion != nil
                && sourceVersion == IngestLocalFileVersion.read(fileDescriptor: sourceHandle.fileDescriptor)
                && sourceVersion == IngestLocalFileVersion.read(fileURL)
            stagedParts.append(IngestAcknowledgedFileProof(
                submitted: filename, sha256: hex, size: partSize,
                localVersion: unchangedSource ? sourceVersion : nil
            ))
            try ioHooks?.beforeWrite()
            try bodyHandle.write(contentsOf: Data("\r\n".utf8))
        }
        try ioHooks?.beforeWrite()
        try bodyHandle.write(contentsOf: Data("--\(boundary)--\r\n".utf8))
        try ioHooks?.beforeSync()
        // Without hooks the body is a temporary copy, rebuilt for every pass and removed once sent,
        // so nothing ever reads it after a crash and flushing it to the drive bought nothing.
        if let ioHooks { try ioHooks.sync(bodyHandle) }
        guard let bodySize = try? bodyURL.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
            throw UploadError.preparationFailed
        }
        guard bodySize <= IngestProtocolV3.maxConnectionBodyBytes else {
            throw UploadError.invalidRequest
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(IngestProtocolV3.headerValue, forHTTPHeaderField: IngestProtocolV3.headerName)
        request.attachLoopbackCapability()
        return PreparedIngestV3Upload(
            request: request, bodyURL: bodyURL, stagedParts: stagedParts,
            submittedSegment: segment, metadata: meta
        )
    }
}

private extension FileHandle {
    func writeMultipartField(boundary: String, name: String, value: String, beforeWrite: (() throws -> Void)?) throws {
        let header = "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n"
        try beforeWrite?()
        try write(contentsOf: Data(header.utf8))
    }

    func writeMultipartFileHeader(
        boundary: String,
        name: String,
        filename: String,
        mimeType: String,
        beforeWrite: (() throws -> Void)?
    ) throws {
        let header = "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\nContent-Type: \(mimeType)\r\n\r\n"
        try beforeWrite?()
        try write(contentsOf: Data(header.utf8))
    }
}
