// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

// The Safari extension's native-messaging handler. Safari gives it one
// extension message per request; it relays that message's frame, unchanged,
// to the solstone app through a socket in the shared app-group container.
// The app answers the extension directly, so a request only acknowledges.

import Darwin
import Foundation
import SafariServices
import os

private let groupIdentifier = "7QCG8V4M6H.app.solstone.observer"
private let socketName = "safari.sock"
private let maxConnections = 16
private let logger = Logger(subsystem: "app.solstone.observer", category: "safari")

/// Sockets this process holds, one per extension connection, oldest first.
private final class RelaySockets: @unchecked Sendable {
    static let shared = RelaySockets()
    private let lock = NSLock()
    private var order: [String] = []
    private var sockets: [String: Entry] = [:]

    final class Entry {
        let lock = NSLock()
        var users = 0 // Protected by the table lock, including waiting writers.
        var fd: Int32?

        func disconnect() {
            if let fd { close(fd) }
            fd = nil
        }

        deinit { disconnect() }
    }

    func acquire(_ connection: String, create: Bool) -> Entry? {
        lock.lock()
        defer { lock.unlock() }
        if let entry = sockets[connection] {
            entry.users += 1
            return entry
        }
        guard create else { return nil }
        if order.count == maxConnections {
            guard let oldest = order.first(where: { sockets[$0]?.users == 0 }) else { return nil }
            order.removeAll { $0 == oldest }
            sockets[oldest] = nil
        }
        let entry = Entry()
        entry.users = 1
        sockets[connection] = entry
        order.append(connection)
        return entry
    }

    func release(_ connection: String, entry: Entry) {
        lock.lock()
        defer { lock.unlock() }
        entry.users -= 1
        if entry.users == 0 && entry.fd == nil {
            order.removeAll { $0 == connection }
            sockets[connection] = nil
        }
    }
}

@objc(SafariWebExtensionHandler)
final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        let item = context.inputItems.first as? NSExtensionItem
        let message = item?.userInfo?[SFExtensionMessageKey] as? [String: Any]
        var reply: [String: Any] = [:]
        // The extension mints connection ids as hex; nothing else is relayed.
        if let message, let connection = message["c"] as? String,
           !connection.isEmpty, connection.utf8.count <= 64,
           connection.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) {
            reply = Self.handle(message, connection: connection)
        }
        let response = NSExtensionItem()
        response.userInfo = [SFExtensionMessageKey: reply]
        context.completeRequest(returningItems: [response], completionHandler: nil)
    }

    private static func handle(_ message: [String: Any], connection: String) -> [String: Any] {
        let closing = message["close"] as? Bool == true
        let text = message["f"] as? String
        guard closing || text != nil else { return ["c": connection] }
        let sockets = RelaySockets.shared
        guard let entry = sockets.acquire(connection, create: !closing) else {
            return closing ? ["c": connection] : ["c": connection, "closed": true]
        }
        entry.lock.lock()
        defer {
            sockets.release(connection, entry: entry)
            entry.lock.unlock()
        }
        guard !closing, let text else {
            entry.disconnect()
            return ["c": connection]
        }
        if entry.fd == nil {
            guard let fd = connectToApp() else {
                logger.notice("connection \(connection.prefix(8), privacy: .public): app unavailable")
                return ["c": connection, "f": [unavailableHelloAck], "closed": true]
            }
            entry.fd = fd
            let open = Data("{\"c\":\"\(connection)\",\"type\":\"safari_open\"}".utf8)
            guard writeFrame(fd, open) else {
                entry.disconnect()
                return ["c": connection, "closed": true]
            }
        }
        guard let fd = entry.fd, writeFrame(fd, Data(text.utf8)) else {
            entry.disconnect()
            return ["c": connection, "closed": true]
        }
        return ["c": connection]
    }

    private static func connectToApp() -> Int32? {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupIdentifier) else {
            logger.error("no app-group container")
            return nil
        }
        let path = container.appendingPathComponent(socketName).path
        var address = sockaddr_un()
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (index, byte) in bytes.enumerated() { raw[index] = byte }
            raw[bytes.count] = 0
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            logger.notice("connect failed: \(errno, privacy: .public)")
            close(fd)
            return nil
        }
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == geteuid() else {
            logger.error("peer uid verification failed")
            close(fd)
            return nil
        }
        return fd
    }

    /// Native-messaging framing: a 32-bit little-endian length, then the bytes.
    private static func writeFrame(_ fd: Int32, _ body: Data) -> Bool {
        var length = UInt32(body.count).littleEndian
        var framed = Data(bytes: &length, count: 4)
        framed.append(body)
        return framed.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let written = write(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                if written < 0 && errno == EINTR { continue }
                if written <= 0 { return false }
                offset += written
            }
            return true
        }
    }

    private static let unavailableHelloAck =
        "{\"type\":\"hello_ack\",\"capture\":\"unavailable\",\"delivery\":\"unknown\",\"freshness_ms\":0,\"destination_generation\":null,\"period_id\":null,\"custody\":{\"full\":false,\"stale\":false},\"version\":\"1.3.0\"}"
}
