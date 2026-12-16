// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import ImportArchiveBridge
import os

public protocol KeyedCustody: AnyObject, Sendable {
    var handle: Data { get }
    func cancel()
    func current() -> Bool
    func read() -> ConnectionProof?
    func admitted() -> Bool
    func revoked()
}

public struct ConnectionProof: Sendable, CustomReflectable {
    public enum Route: Sendable {
        case direct([String], UInt16)
        case relay(String, String, Data)
    }

    private let handle: Data
    private let device: Data
    private let route: Route
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    public init(handle: Data, device: Data, route: Route) {
        self.handle = handle
        self.device = device
        self.route = route
    }

    // Write into Rust's single-use, zeroizing allocation.
    fileprivate func copy(into output: UnsafeMutableBufferPointer<UInt8>) -> Int {
        var offset = 0
        func put(_ bytes: Data) -> Bool {
            guard !bytes.isEmpty, bytes.count <= output.count - offset else { return false }
            bytes.copyBytes(to: output.baseAddress!.advanced(by: offset), count: bytes.count)
            offset += bytes.count
            return true
        }
        func number(_ n: UInt16) -> Bool {
            withUnsafeBytes(of: n.bigEndian) { put(Data($0)) }
        }
        guard handle.count == 16, device.count == 32, put(handle), put(device) else { return 0 }
        switch route {
        case let .direct(ips, port):
            guard port != 0, (1...4).contains(ips.count), number(port),
                  put(Data(ips.joined(separator: ",").utf8)) else { return 0 }
        case let .relay(jid, origin, bundle):
            guard jid.utf8.count == 36, let size = UInt16(exactly: origin.utf8.count),
                  number(0), put(Data(jid.utf8)), number(size), put(Data(origin.utf8)), put(bundle) else { return 0 }
        }
        return offset
    }
}

private final class CallbackOwner: Sendable {
    let slot: any KeyedCustody
    init(_ slot: any KeyedCustody) { self.slot = slot }

    static func borrow(_ context: UnsafeMutableRawPointer?) -> (any KeyedCustody)? {
        guard let context else { return nil }
        return Unmanaged<CallbackOwner>.fromOpaque(context).takeUnretainedValue().slot
    }

    func connect() -> UInt64 {
        slot.handle.withUnsafeBytes { id in
            let callbacks = SolstoneSlot(
                context: Unmanaged.passRetained(self).toOpaque(),
                current: { CallbackOwner.borrow($0)?.current() == true ? 1 : 0 },
                read: { context, bytes, n in
                    guard let bytes, let proof = CallbackOwner.borrow(context)?.read() else { return 0 }
                    return proof.copy(into: UnsafeMutableBufferPointer(start: bytes, count: n))
                },
                admitted: { CallbackOwner.borrow($0)?.admitted() == true ? 1 : 0 },
                revoked: { CallbackOwner.borrow($0)?.revoked() },
                release: { if let context = $0 { Unmanaged<CallbackOwner>.fromOpaque(context).release() } }
            )
            return solstone_keyed_connect(id.bindMemory(to: UInt8.self).baseAddress, id.count, callbacks)
        }
    }
}

private struct DestroyReceipt: Decodable { let destroyed: Bool }

public struct KeyedResponse: Sendable {
    public let status: Int
    public let body: Data
}

public actor KeyedConnection {
    private static let reserved = OSAllocatedUnfairLock(initialState: false)
    private let slot: any KeyedCustody
    private var id: UInt64?
    private var sending: Task<KeyedResponse, Error>?

    private init(_ slot: any KeyedCustody, _ id: UInt64) {
        self.slot = slot
        self.id = id
    }

    private static func blocking<T: Sendable>(_ run: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            SPLFFI.queue.async { continuation.resume(returning: run()) }
        }
    }

    public static func open(_ slot: any KeyedCustody) async throws -> KeyedConnection {
        try await open(slot) { CallbackOwner(slot).connect() }
    }

    static func open(
        _ slot: any KeyedCustody, connect: @escaping @Sendable () -> UInt64
    ) async throws -> KeyedConnection {
        try Task.checkCancellation()
        guard reserved.withLock({ held in
            guard !held else { return false }
            held = true
            return true
        }) else { throw SessionError.notConnected }
        let handle = await withTaskCancellationHandler {
            await blocking(connect)
        } onCancel: {
            slot.cancel()
        }
        guard handle != 0 else {
            reserved.withLock { $0 = false }
            throw SessionError.notConnected
        }
        let owner = KeyedConnection(slot, handle)
        let current = await blocking { slot.current() }
        guard current, !Task.isCancelled else {
            _ = await owner.close()
            throw SessionError.notConnected
        }
        return owner
    }

    private static func dispose(_ id: UInt64) -> Bool {
        let receipt: DestroyReceipt? = try? SPLFFI.callSyncScalar { spl_session_destroy(id) }
        guard receipt?.destroyed == true else { return false }
        reserved.withLock { $0 = false }
        return true
    }

    deinit {
        if let id {
            SPLFFI.queue.async { _ = KeyedConnection.dispose(id) }
        }
    }

    public func close() async -> Bool {
        guard let id else { return false }
        self.id = nil
        if let sending {
            sending.cancel()
            _ = await sending.result
        }
        return await Self.blocking { Self.dispose(id) }
    }

    public func upload(type: String, body: Data) async throws -> KeyedResponse {
        try Task.checkCancellation()
        guard let id, sending == nil, body.count <= 8 * 1024 * 1024,
              type.hasPrefix("multipart/form-data;"), type.utf8.count <= 256,
              type.utf8.allSatisfy({ (32...126).contains($0) }) else { throw SessionError.notConnected }
        let slot = self.slot
        let operation = Task {
            try await withThrowingTaskGroup(of: KeyedResponse.self) { group in
                group.addTask { try await Self.send(id: id, slot: slot, type: type, body: body) }
                group.addTask {
                    try await Task.sleep(for: .seconds(60))
                    throw URLError(.timedOut)
                }
                defer { group.cancelAll() }
                guard let response = try await group.next() else { throw CancellationError() }
                return response
            }
        }
        sending = operation
        defer { sending = nil }
        do {
            let response = try await withTaskCancellationHandler {
                try await operation.value
            } onCancel: { operation.cancel() }
            let current = await Self.blocking { slot.current() }
            guard current, self.id == id, !Task.isCancelled else { throw SessionError.notConnected }
            return response
        } catch {
            _ = await close()
            throw error
        }
    }

    private struct Request: Encodable {
        let method = "POST"
        let path = "/app/devices/ingest"
        let headers: [[String]]
        let content_length: Int
        let omit_default_accept = true
    }
    private struct Open: Decodable { let stream_handle: UInt64 }
    private struct Write: Decodable { let written: Int }
    private struct Finish: Decodable { let finished: Bool }
    private struct Event: Decodable {
        let kind: String
        let status: Int?
        let headers: [[String]]?
        let data_b64: String?
    }

    private static func send(id: UInt64, slot: any KeyedCustody, type: String, body: Data) async throws -> KeyedResponse {
        @Sendable func check() async throws {
            try Task.checkCancellation()
            guard await blocking({ slot.current() }) else { throw SessionError.notConnected }
            try Task.checkCancellation()
        }
        try await check()
        let request = Request(headers: [["Content-Type", type], ["X-Solstone-Protocol-Version", "3"]],
                              content_length: body.count)
        let opened: Open = try await SPLFFI.callAsync(request) { spl_stream_open(id, $0, $1) }
        let handle = opened.stream_handle
        return try await withTaskCancellationHandler {
            do {
                try await check()
                if !body.isEmpty {
                    let write: Write = try await SPLFFI.callAsyncScalar {
                        body.withUnsafeBytes { spl_stream_write(handle, $0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
                    }
                    guard write.written == body.count else { throw URLError(.cannotWriteToFile) }
                }
                try await check()
                let finish: Finish = try await SPLFFI.callAsyncScalar { spl_stream_finish_write(handle) }
                guard finish.finished else { throw SessionError.notConnected }
                var status: Int?
                var length = 0
                var bytes = Data()
                while true {
                    try await check()
                    let event: Event = try await SPLFFI.callAsyncScalar { spl_stream_read(handle) }
                    switch event.kind {
                    case "head":
                        guard status == nil, let code = event.status, (100...599).contains(code) else {
                            throw URLError(.badServerResponse)
                        }
                        if code < 200 { continue }
                        length = try responseLength(code, event.headers ?? [])
                        status = code
                    case "chunk":
                        guard status != nil, let text = event.data_b64, let chunk = Data(base64Encoded: text),
                              chunk.count <= length - bytes.count else { throw URLError(.badServerResponse) }
                        bytes.append(chunk)
                    case "complete":
                        guard let status, bytes.count == length else { throw URLError(.badServerResponse) }
                        return KeyedResponse(status: status, body: bytes)
                    default:
                        throw URLError(.badServerResponse)
                    }
                }
            } catch {
                await blocking { spl_bytes_free(spl_stream_cancel(handle)) }
                throw error
            }
        } onCancel: {
            SPLFFI.queue.async { spl_bytes_free(spl_stream_cancel(handle)) }
        }
    }

    static func responseLength(_ status: Int, _ headers: [[String]]) throws -> Int {
        guard headers.allSatisfy({ $0.count == 2 && $0[0].lowercased() != "transfer-encoding" }) else {
            throw URLError(.badServerResponse)
        }
        let lengths = headers.filter { $0[0].lowercased() == "content-length" }
        guard lengths.count <= 1 else { throw URLError(.badServerResponse) }
        if status == 204 || status == 304 { return 0 }
        guard let text = lengths.first?[1].trimmingCharacters(in: .whitespaces),
              text.utf8.allSatisfy({ (48...57).contains($0) }),
              let n = Int(text), n <= 65536 else { throw URLError(.badServerResponse) }
        return n
    }
}
