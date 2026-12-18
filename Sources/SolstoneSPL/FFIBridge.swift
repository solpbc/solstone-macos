// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Darwin
import Foundation
import ImportArchiveBridge

/// Uniquely owned non-COW byte buffer whose storage is wiped with `memset_s`
/// before deallocation on every exit path (normal return, error, or cancellation).
public final class WipedBytes: @unchecked Sendable {
    private var buffer: UnsafeMutableBufferPointer<UInt8>

    public init(copying bytes: UnsafeRawBufferPointer) {
        let count = bytes.count
        guard count > 0, let source = bytes.baseAddress else {
            self.buffer = UnsafeMutableBufferPointer(start: nil, count: 0)
            return
        }
        let allocated = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: count)
        if let dest = allocated.baseAddress {
            dest.initialize(from: source.assumingMemoryBound(to: UInt8.self), count: count)
        }
        self.buffer = allocated
    }

    public init(copying data: Data) {
        let count = data.count
        guard count > 0 else {
            self.buffer = UnsafeMutableBufferPointer(start: nil, count: 0)
            return
        }
        let allocated = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: count)
        if let dest = allocated.baseAddress {
            data.withUnsafeBytes { raw in
                if let src = raw.baseAddress {
                    dest.initialize(from: src.assumingMemoryBound(to: UInt8.self), count: count)
                }
            }
        }
        self.buffer = allocated
    }

    public var baseAddress: UnsafePointer<UInt8>? {
        buffer.baseAddress.map { UnsafePointer($0) }
    }

    public var count: Int {
        buffer.count
    }

    /// Wipes every byte in place immediately. Safe to call repeatedly and called
    /// unconditionally in `deinit`.
    public func wipe() {
        guard let base = buffer.baseAddress, buffer.count > 0 else {
            return
        }
        _ = memset_s(base, buffer.count, 0, buffer.count)
    }

    /// Test-only helper to inspect bytes before deallocation (for wipe verification).
    func snapshotBytesForTesting() -> [UInt8] {
        guard let base = buffer.baseAddress, buffer.count > 0 else {
            return []
        }
        return Array(UnsafeBufferPointer(start: base, count: buffer.count))
    }

    deinit {
        wipe()
        buffer.deallocate()
    }
}

/// Wipes a `Data` value's mutable bytes in place when uniquely referenced.
public func wipeDataInPlace(_ data: inout Data) {
    let count = data.count
    guard count > 0 else { return }
    data.withUnsafeMutableBytes { raw in
        guard let base = raw.baseAddress, raw.count > 0 else { return }
        _ = memset_s(base, raw.count, 0, raw.count)
    }
}

/// Decoded error payload from `spl-client`'s secret-free JSON error envelope.
struct FFIAbiError: Error, Decodable, Sendable, Equatable, CustomStringConvertible {
    struct PairLinkDetail: Decodable, Sendable, Equatable {
        let kind: String
        let expected: Int?
        let got: Int?
        let address: String?
        let count: UInt8?
        let addressType: UInt8?
        let tag: UInt8?
        let version: UInt8?
        let symbol: String?

        enum CodingKeys: String, CodingKey {
            case kind, expected, got, address, count, tag, version, symbol
            case addressType = "address_type"
        }
    }

    struct UnknownJournalDetail: Decodable, Sendable, Equatable {
        let address: String?
        let jid: String?
    }

    struct CandidateOutcomeDetail: Decodable, Sendable, Equatable {
        let ordinal: Int
        let host: String
        let port: UInt16
        let succeeded: Bool
        let errorCode: String?
        let alertCode: UInt8?
        let unknownJournalJid: String?

        enum CodingKeys: String, CodingKey {
            case ordinal, host, port, succeeded
            case errorCode = "error_code"
            case alertCode = "alert_code"
            case unknownJournalJid = "unknown_journal_jid"
        }
    }

    let code: String
    let message: String
    let pairLink: PairLinkDetail?
    let httpStatus: UInt16?
    let alertCode: UInt8?
    let windowClosed: Bool?
    let relayError: String?
    let relayWsClose: UInt16?
    let relayUpgradeStatus: UInt16?
    let failure: String?
    let unknownJournal: UnknownJournalDetail?
    let peerResetReason: String?
    let peerResetCode: UInt8?
    let timedOut: Bool?
    let outcomes: [CandidateOutcomeDetail]?

    enum CodingKeys: String, CodingKey {
        case code, message, failure, outcomes
        case pairLink = "pair_link"
        case httpStatus = "http_status"
        case alertCode = "alert_code"
        case windowClosed = "window_closed"
        case relayError = "relay_error"
        case relayWsClose = "relay_ws_close"
        case relayUpgradeStatus = "relay_upgrade_status"
        case unknownJournal = "unknown_journal"
        case peerResetReason = "peer_reset_reason"
        case peerResetCode = "peer_reset_code"
        case timedOut = "timed_out"
    }

    static func simple(code: String, message: String) -> FFIAbiError {
        FFIAbiError(
            code: code,
            message: message,
            pairLink: nil,
            httpStatus: nil,
            alertCode: nil,
            windowClosed: nil,
            relayError: nil,
            relayWsClose: nil,
            relayUpgradeStatus: nil,
            failure: nil,
            unknownJournal: nil,
            peerResetReason: nil,
            peerResetCode: nil,
            timedOut: nil,
            outcomes: nil
        )
    }

    var description: String {
        "FFIAbiError(code: \(code))"
    }
}

private struct FFIEnvelope<Value: Decodable>: Decodable {
    let ok: Bool
    let value: Value?
    let error: FFIAbiError?
}

struct FFIEmptyRequest: Encodable {}

public enum SPLFFI {
    /// Dedicated concurrent queue for all blocking C FFI calls so MainActor and
    /// Swift 6's bounded cooperative thread pool are never blocked.
    public static let queue = DispatchQueue(
        label: "app.solstone.spl.ffi",
        qos: .userInitiated,
        attributes: .concurrent
    )

    /// Encodes `payload` into a uniquely owned `WipedBytes` buffer and wipes the
    /// intermediate `JSONEncoder` `Data` in place before returning.
    static func encodeWiped<Request: Encodable>(_ payload: Request) throws -> WipedBytes {
        var encoded = try JSONEncoder().encode(payload)
        defer { wipeDataInPlace(&encoded) }
        return WipedBytes(copying: encoded)
    }

    private static func decodeEnvelopeBytes<Value: Decodable>(
        pointer: UnsafeMutablePointer<UInt8>,
        length: Int,
        as type: Value.Type = Value.self
    ) throws -> Value {
        let noCopy = Data(bytesNoCopy: pointer, count: length, deallocator: .none)
        let envelope: FFIEnvelope<Value>
        do {
            envelope = try JSONDecoder().decode(FFIEnvelope<Value>.self, from: noCopy)
        } catch {
            throw FFIAbiError.simple(code: "decode", message: "malformed ffi envelope")
        }
        if envelope.ok, let value = envelope.value {
            return value
        }
        if let error = envelope.error {
            throw error
        }
        throw FFIAbiError.simple(code: "decode", message: "incomplete ffi envelope")
    }

    /// Decodes a `SplBytes` response envelope zero-copy directly from Rust memory
    /// inside `defer { spl_bytes_free(raw) }`, guarding empty / `NULL` buffers.
    static func decodeAndFree<Value: Decodable>(_ raw: SplBytes, as type: Value.Type = Value.self) throws -> Value {
        defer { spl_bytes_free(raw) }
        guard let ptr = raw.ptr, raw.len > 0 else {
            throw FFIAbiError.simple(code: "empty_response", message: "empty ffi response")
        }
        return try decodeEnvelopeBytes(pointer: ptr, length: raw.len, as: type)
    }

    /// Shared single-owner decode path for `callSyncScalarSkippingExact`, separated so unit
    /// tests can verify exact-once buffer freeing and `JSONDecoder` bypass without calling
    /// `spl_bytes_free` on Swift-allocated memory.
    static func decodeBufferSkippingExact<Value: Decodable>(
        pointer: UnsafeMutablePointer<UInt8>?,
        length: Int,
        emptyPayload: StaticString,
        as type: Value.Type = Value.self,
        free: () -> Void
    ) throws -> Value? {
        defer { free() }
        guard let pointer, length > 0 else {
            throw FFIAbiError.simple(code: "empty_response", message: "empty ffi response")
        }
        let matched = emptyPayload.withUTF8Buffer { expected -> Bool in
            guard !expected.isEmpty, length == expected.count, let base = expected.baseAddress else {
                return false
            }
            return memcmp(pointer, base, length) == 0
        }
        if matched {
            return nil
        }
        return try decodeEnvelopeBytes(pointer: pointer, length: length, as: type)
    }

    /// Synchronous FFI call taking an `Encodable` JSON request routed through `WipedBytes`.
    static func callSync<Request: Encodable, Value: Decodable>(
        _ request: Request,
        as type: Value.Type = Value.self,
        invoke: (UnsafePointer<UInt8>?, Int) -> SplBytes
    ) throws -> Value {
        let wiped = try encodeWiped(request)
        defer { wiped.wipe() }
        let raw = invoke(wiped.baseAddress, wiped.count)
        return try decodeAndFree(raw, as: type)
    }

    /// Synchronous FFI call taking no JSON request payload.
    static func callSyncScalar<Value: Decodable>(
        as type: Value.Type = Value.self,
        invoke: () -> SplBytes
    ) throws -> Value {
        let raw = invoke()
        return try decodeAndFree(raw, as: type)
    }

    /// Synchronous FFI call taking no JSON request payload that returns `nil` immediately
    /// without instantiating `JSONDecoder` when the buffer matches `emptyPayload` byte-for-byte.
    static func callSyncScalarSkippingExact<Value: Decodable>(
        emptyPayload: StaticString,
        as type: Value.Type = Value.self,
        invoke: () -> SplBytes
    ) throws -> Value? {
        let raw = invoke()
        return try decodeBufferSkippingExact(
            pointer: raw.ptr,
            length: raw.len,
            emptyPayload: emptyPayload,
            as: type,
            free: { spl_bytes_free(raw) }
        )
    }

    /// Asynchronous FFI call taking an `Encodable` JSON request routed through `WipedBytes`,
    /// executing the blocking C call on the dedicated `SPLFFI.queue`.
    static func callAsync<Request: Encodable & Sendable, Value: Decodable & Sendable>(
        _ request: Request,
        as type: Value.Type = Value.self,
        invoke: @escaping @Sendable (UnsafePointer<UInt8>?, Int) -> SplBytes
    ) async throws -> Value {
        let wiped = try encodeWiped(request)
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                defer { wiped.wipe() }
                let raw = invoke(wiped.baseAddress, wiped.count)
                do {
                    let value = try decodeAndFree(raw, as: type)
                    continuation.resume(returning: value)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Asynchronous FFI call taking no JSON request payload, dispatched onto `SPLFFI.queue`.
    static func callAsyncScalar<Value: Decodable & Sendable>(
        as type: Value.Type = Value.self,
        invoke: @escaping @Sendable () -> SplBytes
    ) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                let raw = invoke()
                do {
                    let value = try decodeAndFree(raw, as: type)
                    continuation.resume(returning: value)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
