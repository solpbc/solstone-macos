// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation

internal enum JournalLink: Equatable {
    case unrelated
    case invalid
    case destination(JournalWindowDestination)
    /// `solstone://tile/<tl_…>`: open a tile the owner already added.
    case tile(String)

    init(_ raw: String) {
        if let join = SocialJoinLink.classify(raw) {
            self = join
            return
        }
        if let root = Self.classifyJournalRoot(raw) {
            self = root
            return
        }
        if let components = URLComponents(string: raw),
           components.scheme?.lowercased() == "solstone", components.host?.lowercased() == "tile" {
            self = WebTileLink.tileID(from: raw).map { .tile($0) } ?? .invalid
            return
        }
        let parts = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let address = String(parts[0])
        guard let components = URLComponents(string: address) else {
            self = .unrelated
            return
        }
        let scheme = components.scheme?.lowercased()
        let host = components.host?.lowercased()
        let isAppLink = scheme == "solstone" && host == "open"
        let isWebLink = scheme == "https"
            && host == "go.solstone.app"
            && (components.path == "/j" || components.path.hasPrefix("/j/"))
        guard isAppLink || isWebLink else {
            self = .unrelated
            return
        }
        // A query on the HTTPS `/j` link carries nothing of ours (chat apps append
        // their own), so it is ignored. Some browsers hand the app link over as
        // `solstone://open/#…`. Validate the original fragment bytes without decoding.
        let hasAllowedPath = isWebLink
            ? components.percentEncodedPath == "/j"
            : ["", "/"].contains(components.percentEncodedPath)
        guard components.user == nil,
              components.password == nil,
              components.port == nil,
              isWebLink || components.query == nil,
              hasAllowedPath,
              parts.count == 2
        else {
            self = .invalid
            return
        }
        let token = parts[1]
        let fields = token.split(separator: "~", omittingEmptySubsequences: false)
        guard (1...2).contains(fields.count),
              (1...512).contains(fields[0].utf8.count),
              fields[0].utf8.allSatisfy({ byte in
                  (65...90).contains(byte) || (97...122).contains(byte)
                    || (48...57).contains(byte) || byte == 45 || byte == 95
              }),
              fields.count == 1 || (fields[1].utf8.count == 6
                && fields[1].utf8.allSatisfy({ (48...57).contains($0) })),
              let destination = JournalWindowDestination(path: "/app/open/" + token)
        else {
            self = .invalid
            return
        }
        self = .destination(destination)
    }

    /// `solstone://journal` (with optional single trailing `/`) brings the journal forward.
    /// Anything else targeting `solstone://` with host `journal` (including whitespace-padded
    /// forms that `translatePairingLink` would trim) is `.invalid` so it never enters pairing.
    private static func classifyJournalRoot(_ raw: String) -> JournalLink? {
        let rawBytes = Array(raw.utf8)
        let rootBytes = Array("solstone://journal".utf8)
        let rootSlashBytes = Array("solstone://journal/".utf8)
        if (rawBytes.count == rootBytes.count && zip(rawBytes, rootBytes).allSatisfy { asciiLower($0) == $1 })
            || (rawBytes.count == rootSlashBytes.count && zip(rawBytes, rootSlashBytes).allSatisfy { asciiLower($0) == $1 }) {
            return .destination(.root)
        }
        let trimmedBytes = Array(raw.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        let scheme = Array("solstone://".utf8)
        guard trimmedBytes.count >= scheme.count,
              zip(trimmedBytes, scheme).allSatisfy({ asciiLower($0) == $1 })
        else { return nil }
        let authorityStart = scheme.count
        let authorityEnd = trimmedBytes[authorityStart...].firstIndex(where: { [0x2F, 0x3F, 0x23].contains($0) })
            ?? trimmedBytes.endIndex
        let authority = trimmedBytes[authorityStart..<authorityEnd]
        let hostStart = authority.lastIndex(of: 0x40).map { $0 + 1 } ?? authorityStart
        let hostEnd = trimmedBytes[hostStart..<authorityEnd].firstIndex(of: 0x3A) ?? authorityEnd
        guard trimmedBytes[hostStart..<hostEnd].map(asciiLower) == Array("journal".utf8) else { return nil }
        return .invalid
    }

    private static func asciiLower(_ byte: UInt8) -> UInt8 {
        (65...90).contains(byte) ? byte + 32 : byte
    }
}

/// `solstone://social/join?space=<ref>` hands a shared space invite to the journal, which asks
/// the owner before anything joins. The ref is as private as an open token: never log it.
internal enum SocialJoinLink {
    static let journalPath = "/app/experiences/"

    /// Nil when the link is not under `solstone://social`; anything there other than one
    /// well-formed join is `.invalid`.
    static func classify(_ raw: String) -> JournalLink? {
        let bytes = Array(raw.utf8)
        let scheme = Array("solstone://".utf8)
        guard bytes.count >= scheme.count,
              zip(bytes, scheme).allSatisfy({ lowercased($0) == $1 })
        else { return nil }
        let authorityStart = scheme.count
        let authorityEnd = bytes[authorityStart...].firstIndex(where: { [0x2F, 0x3F, 0x23].contains($0) })
            ?? bytes.endIndex
        let authority = bytes[authorityStart..<authorityEnd]
        let hostStart = authority.lastIndex(of: 0x40).map { $0 + 1 } ?? authorityStart
        let hostEnd = bytes[hostStart..<authorityEnd].firstIndex(of: 0x3A) ?? authorityEnd
        guard bytes[hostStart..<hostEnd].map(lowercased) == Array("social".utf8) else { return nil }

        let prefix = Array("/join?space=".utf8)
        let rest = bytes[authorityEnd...]
        guard hostStart == authorityStart, hostEnd == authorityEnd,
              rest.starts(with: prefix)
        else { return .invalid }
        let value = rest.dropFirst(prefix.count)
        guard !value.contains(0x26), !value.contains(0x23),
              let ref = String(bytes: value, encoding: .utf8)?.removingPercentEncoding,
              let destination = destination(forSpaceRef: ref)
        else { return .invalid }
        return .destination(destination)
    }

    /// Builds the journal window destination for a validated shared space ref.
    static func destination(forSpaceRef ref: String) -> JournalWindowDestination? {
        guard isValidSpaceRef(ref) else { return nil }
        return JournalWindowDestination(path: journalPath, query: "join=" + encodeURIComponent(ref))
    }

    /// Builds the browser one-time link target for a validated shared space ref.
    static func browserTarget(forSpaceRef ref: String) -> String? {
        guard isValidSpaceRef(ref) else { return nil }
        return journalPath + "?join=" + encodeURIComponent(ref)
    }

    /// Extracts and re-validates the shared space ref when `destination` is a social join link.
    static func spaceRef(from destination: JournalWindowDestination) -> String? {
        guard destination.path == journalPath,
              destination.fragment == nil,
              let query = destination.query
        else { return nil }
        let prefix = "join="
        guard query.hasPrefix(prefix) else { return nil }
        let encoded = query.dropFirst(prefix.count)
        guard !encoded.isEmpty,
              !encoded.contains("&"),
              !encoded.contains("#"),
              let ref = String(encoded).removingPercentEncoding,
              isValidSpaceRef(ref)
        else { return nil }
        return ref
    }

    /// `at:space/<did>/app.solstone.memory.shared/<record key>`, at most 2048 bytes.
    static func isValidSpaceRef(_ ref: String) -> Bool {
        let bytes = Array(ref.utf8)
        let prefix = Array("at:space/".utf8)
        guard bytes.count <= 2048, bytes.starts(with: prefix) else { return false }
        let parts = bytes.dropFirst(prefix.count).split(separator: 0x2F, omittingEmptySubsequences: false)
        guard parts.count == 3,
              isValidDID(Array(parts[0])),
              parts[1].elementsEqual("app.solstone.memory.shared".utf8)
        else { return false }
        let key = parts[2]
        return (1...512).contains(key.count)
            && !key.elementsEqual(".".utf8) && !key.elementsEqual("..".utf8)
            && key.allSatisfy { isAlphanumeric($0) || [0x2E, 0x5F, 0x7E, 0x3A, 0x2D].contains($0) }
    }

    private static func isValidDID(_ did: [UInt8]) -> Bool {
        let plc = Array("did:plc:".utf8)
        let web = Array("did:web:".utf8)
        if did.starts(with: plc) {
            let id = did.dropFirst(plc.count)
            return id.count == 24 && id.allSatisfy { (97...122).contains($0) || (50...55).contains($0) }
        }
        guard did.starts(with: web), did.count > web.count, did[web.count] != 0x25 else { return false }
        var index = web.count
        while index < did.count {
            let byte = did[index]
            if isAlphanumeric(byte) || byte == 0x2E || byte == 0x2D {
                index += 1
            } else if byte == 0x25, did[index...].starts(with: "%3A".utf8) {
                index += 3
            } else {
                return false
            }
        }
        return true
    }

    /// JavaScript `encodeURIComponent`: everything but `A-Z a-z 0-9 - _ . ! ~ * ' ( )` is escaped.
    static func encodeURIComponent(_ value: String) -> String {
        var encoded = ""
        for byte in value.utf8 {
            if isAlphanumeric(byte) || [0x2D, 0x5F, 0x2E, 0x21, 0x7E, 0x2A, 0x27, 0x28, 0x29].contains(byte) {
                encoded.append(Character(Unicode.Scalar(byte)))
            } else {
                encoded += String(format: "%%%02X", byte)
            }
        }
        return encoded
    }

    private static func isAlphanumeric(_ byte: UInt8) -> Bool {
        (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte)
    }

    private static func lowercased(_ byte: UInt8) -> UInt8 {
        (65...90).contains(byte) ? byte + 32 : byte
    }
}
