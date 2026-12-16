// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Darwin
import Foundation
import ImportArchiveBridge

public enum EnrollmentResult: Int32, Sendable {
    case notAttempted = 0, uncertain, acknowledged
}

public struct EnrollmentStage: Sendable, CustomReflectable {
    public let jid: String
    public let handle, cid, ca, leaf, spki: Data
    public let signingKey, deviceKey: Data
    public let addresses: [String]
    public let port: UInt16
    public let origin: String?
    public let bundle: Data?
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

private final class NativeSave {
    let write: @Sendable (EnrollmentStage) -> Bool
    private var used = false

    init(_ write: @escaping @Sendable (EnrollmentStage) -> Bool) { self.write = write }

    // Rust calls synchronously on this thread and never retains the context.
    func receive(_ stage: SolstoneStage) -> Bool {
        guard !used else { return false }
        used = true
        func field(_ bytes: SolstoneSpan, secret: Bool = false) -> Data? {
            guard let pointer = bytes.ptr, (1...65535).contains(bytes.len) else { return nil }
            if !secret { return Data(bytes: pointer, count: bytes.len) }
            let copy = UnsafeMutableRawPointer.allocate(byteCount: bytes.len, alignment: 1)
            copy.copyMemory(from: pointer, byteCount: bytes.len)
            return Data(bytesNoCopy: copy, count: bytes.len, deallocator: .custom { buffer, size in
                _ = memset_s(buffer, size, 0, size)
                buffer.deallocate()
            })
        }
        func text(_ bytes: SolstoneSpan) -> String? {
            field(bytes).flatMap { String(data: $0, encoding: .utf8) }
        }
        guard let jid = text(stage.jid), let handle = field(stage.handle), let cid = field(stage.cid),
              let ca = field(stage.ca), let leaf = field(stage.leaf), let spki = field(stage.spki),
              let signing = field(stage.private_key, secret: true),
              let device = field(stage.device_key, secret: true),
              handle.count == 16, cid.count == 32, device.count == 32 else { return false }
        let addresses: [String]
        let origin: String?
        let bundle: Data?
        if stage.port == 0 {
            guard stage.addresses.len == 0, let relay = text(stage.origin),
                  let access = field(stage.bundle, secret: true) else { return false }
            addresses = []
            origin = relay
            bundle = access
        } else {
            guard stage.origin.len == 0, stage.bundle.len == 0, let list = text(stage.addresses) else { return false }
            addresses = list.components(separatedBy: ",")
            guard (1...4).contains(addresses.count), !addresses.contains("") else { return false }
            origin = nil
            bundle = nil
        }
        return write(EnrollmentStage(
            jid: jid, handle: handle, cid: cid, ca: ca, leaf: leaf, spki: spki,
            signingKey: signing, deviceKey: device,
            addresses: addresses, port: stage.port, origin: origin, bundle: bundle
        ))
    }
}

public enum KeyedEnrollment {
    public static func accepts(_ link: Data) -> Bool {
        guard (1...1024).contains(link.count) else { return false }
        let result: String? = try? link.withUnsafeBytes { raw in
            try SPLFFI.decodeAndFree(solstone_invitation(raw.bindMemory(to: UInt8.self).baseAddress, raw.count), as: String.self)
        }
        return result == "direct" || result == "relay"
    }

    public static func enroll(
        link: Data, label: String, save: @escaping @Sendable (EnrollmentStage) -> Bool
    ) -> EnrollmentResult {
        guard !Thread.isMainThread, (1...1024).contains(link.count),
              (1...256).contains(label.utf8.count) else { return .notAttempted }
        let input = WipedBytes(copying: link)
        defer { input.wipe() }
        let writer = NativeSave(save)
        let result = withExtendedLifetime(writer) {
            Array(label.utf8).withUnsafeBufferPointer { name in
                solstone_enroll(input.baseAddress, input.count, name.baseAddress, name.count,
                                Unmanaged.passUnretained(writer).toOpaque()) { context, record in
                    guard let context, let record else { return 0 }
                    let callback = Unmanaged<NativeSave>.fromOpaque(context).takeUnretainedValue()
                    return callback.receive(record.pointee) ? 1 : 0
                }
            }
        }
        return EnrollmentResult(rawValue: result) ?? .uncertain
    }

    public static func compare(jid: String, cid: Data, ca: Data, leaf: Data, spki: Data) throws -> MarkRenderSpec {
        guard !Thread.isMainThread, jid.utf8.count == 36, cid.count == 32 else { throw MarkError.invalidJournalID }
        var payload = Data(jid.utf8)
        payload.append(cid)
        for certificate in [ca, leaf, spki] {
            guard let count = UInt16(exactly: certificate.count), count > 0 else { throw MarkError.invalidJournalID }
            withUnsafeBytes(of: count.bigEndian) { payload.append(contentsOf: $0) }
            payload.append(certificate)
        }
        return try payload.withUnsafeBytes { raw in
            try SPLFFI.decodeAndFree(solstone_comparison(raw.bindMemory(to: UInt8.self).baseAddress, raw.count), as: MarkRenderSpec.self)
        }
    }
}
