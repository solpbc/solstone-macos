// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Crypto
import Darwin
import Foundation
import Network
import os
import Security
@testable import SolstoneSPL

/// Test-only local TLS 1.3 mTLS + SPL/1 mux server for exercising the real
/// `RustTunnelSession` + `TunnelSupervisor` + Rust loopback bridge end-to-end
/// inside `swift test` without any external fixtures or test symbols in production code.
final class TestLocalSPLPeer: @unchecked Sendable {
    struct CertBundle: @unchecked Sendable {
        let caCertPEM: String
        let serverCertPEM: String
        let serverKeyPEM: String
        let clientCertPEM: String
        let clientKeyPEM: String
        let instanceID: String
        let clientFingerprint: String
        let serverIdentity: sec_identity_t
    }

    enum ResponsePlan: Sendable {
        case raw(Data)
        case chunkedDelay(first: Data, delayMs: Int, second: Data)
        case holdOpenUntilReset
        case peerReset(ResetReason)
        case dropCarrierAfterAccept
    }

    private let queue = DispatchQueue(label: "test.spl.local.peer", qos: .userInitiated)
    private let lock = NSLock()
    private let bundle: CertBundle
    private var listener: NWListener?
    private var connections: [NWConnection] = []
    private var connectionStates: [ObjectIdentifier: MuxConnectionState] = [:]
    private var _acceptedCarriers = 0
    private var _requestHandler: @Sendable (String, String, [(String, String)], Data) -> ResponsePlan
    private var _onStreamData: (@Sendable (UInt32, Int) -> ResetReason?)?

    var port: UInt16 {
        listener?.port?.rawValue ?? 0
    }

    var acceptedCarriers: Int {
        lock.withLock { _acceptedCarriers }
    }

    init(
        bundle: CertBundle,
        requestHandler: @escaping @Sendable (String, String, [(String, String)], Data) -> ResponsePlan
    ) {
        self.bundle = bundle
        self._requestHandler = requestHandler
    }

    func setHandler(_ handler: @escaping @Sendable (String, String, [(String, String)], Data) -> ResponsePlan) {
        lock.withLock { _requestHandler = handler }
    }

    /// Optional callback invoked when a stream's buffered request bytes reach or exceed `threshold`
    /// before CLOSE (used to observe zero-credit upload window exhaustion and optionally send RESET).
    func setStreamDataObserver(_ observer: (@Sendable (UInt32, Int) -> ResetReason?)?) {
        lock.withLock { _onStreamData = observer }
    }

    func notifyStreamData(streamID: UInt32, totalBytes: Int, connection: NWConnection) -> Bool {
        guard let observer = lock.withLock({ _onStreamData }) else { return false }
        if let resetReason = observer(streamID, totalBytes) {
            let f = Self.encodeFrame(streamID: streamID, flags: 0x08, payload: Data([resetReason.rawValue]))
            connection.send(content: f, completion: .contentProcessed { _ in })
            return true
        }
        return false
    }

    func start(rejectClientCertWithAlert: Bool = false, port: UInt16? = nil) async throws -> UInt16 {
        let tlsOptions = NWProtocolTLS.Options()
        let sec = tlsOptions.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(sec, .TLSv13)
        sec_protocol_options_set_max_tls_protocol_version(sec, .TLSv13)
        sec_protocol_options_set_local_identity(sec, bundle.serverIdentity)
        sec_protocol_options_set_peer_authentication_required(sec, true)

        if !rejectClientCertWithAlert {
            let caAnchors = try CertChain.certificates(fromPEM: bundle.caCertPEM)
            sec_protocol_options_set_verify_block(sec, { _, trust, complete in
                let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
                SecTrustSetPolicies(secTrust, SecPolicyCreateBasicX509())
                SecTrustSetAnchorCertificates(secTrust, caAnchors as CFArray)
                SecTrustSetAnchorCertificatesOnly(secTrust, true)
                var err: CFError?
                complete(SecTrustEvaluateWithError(secTrust, &err))
            }, queue)
        }

        let params = NWParameters(tls: tlsOptions, tcp: NWProtocolTCP.Options())
        let nwPort: NWEndpoint.Port = port.flatMap(NWEndpoint.Port.init(rawValue:)) ?? .any
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: nwPort)
        let listener = try NWListener(using: params)
        self.listener = listener

        let readyPort: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let settled = OSAllocatedUnfairLock(initialState: false)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    let shouldResume = settled.withLock { done -> Bool in
                        if done { return false }
                        done = true
                        return true
                    }
                    guard shouldResume else { return }
                    if let p = listener.port?.rawValue, p != 0 {
                        continuation.resume(returning: p)
                    } else {
                        continuation.resume(throwing: LoopbackProxyError.listenerMissingPort)
                    }
                case .failed(let err):
                    let shouldResume = settled.withLock { done -> Bool in
                        if done { return false }
                        done = true
                        return true
                    }
                    if shouldResume {
                        continuation.resume(throwing: err)
                    }
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] conn in
                self?.accept(conn)
            }
            listener.start(queue: queue)
        }
        return readyPort
    }

    func dropAllCarriers() {
        let active: [NWConnection] = lock.withLock {
            let copy = connections
            connections.removeAll()
            connectionStates.removeAll()
            return copy
        }
        for conn in active {
            conn.cancel()
        }
    }

    func stop() {
        dropAllCarriers()
        listener?.cancel()
        listener = nil
    }

    private func accept(_ connection: NWConnection) {
        let state = MuxConnectionState(peer: self, connection: connection)
        let key = ObjectIdentifier(connection)
        lock.withLock {
            connections.append(connection)
            connectionStates[key] = state
            _acceptedCarriers += 1
        }
        connection.stateUpdateHandler = { [weak self, weak connection] newState in
            if case .cancelled = newState, let connection {
                self?.lock.withLock {
                    self?.connections.removeAll { $0 === connection }
                    self?.connectionStates.removeValue(forKey: ObjectIdentifier(connection))
                }
            } else if case .failed = newState, let connection {
                self?.lock.withLock {
                    self?.connections.removeAll { $0 === connection }
                    self?.connectionStates.removeValue(forKey: ObjectIdentifier(connection))
                }
            }
        }
        connection.start(queue: queue)
        state.readLoop()
    }

    func handleStream(
        streamID: UInt32,
        rawRequest: Data,
        connection: NWConnection
    ) {
        let handler = lock.withLock { _requestHandler }
        let (method, path, headers, body) = Self.parseHTTPRequest(rawRequest)
        let plan = handler(method, path, headers, body)
        switch plan {
        case .raw(let responseBytes):
            var frames = Data()
            var offset = 0
            let chunkSize = 32 * 1024
            while offset < responseBytes.count {
                let end = min(offset + chunkSize, responseBytes.count)
                let slice = Data(responseBytes[offset..<end])
                let isLast = end == responseBytes.count
                let flags: UInt8 = isLast ? (0x02 | 0x04) : 0x02
                frames.append(Self.encodeFrame(streamID: streamID, flags: flags, payload: slice))
                offset = end
            }
            if responseBytes.isEmpty {
                frames.append(Self.encodeFrame(streamID: streamID, flags: 0x04, payload: Data()))
            }
            connection.send(content: frames, completion: .contentProcessed { _ in })

        case .chunkedDelay(let first, let delayMs, let second):
            let f1 = Self.encodeFrame(streamID: streamID, flags: 0x02, payload: first)
            connection.send(content: f1, completion: .contentProcessed { [queue] _ in
                queue.asyncAfter(deadline: .now() + .milliseconds(delayMs)) {
                    let f2 = Self.encodeFrame(streamID: streamID, flags: 0x02 | 0x04, payload: second)
                    connection.send(content: f2, completion: .contentProcessed { _ in })
                }
            })

        case .holdOpenUntilReset:
            // Send 200 head with no Content-Length and hold stream open without CLOSE.
            let head = Data("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\r\n: open\n\n".utf8)
            let f = Self.encodeFrame(streamID: streamID, flags: 0x02, payload: head)
            connection.send(content: f, completion: .contentProcessed { _ in })

        case .peerReset(let reason):
            let f = Self.encodeFrame(streamID: streamID, flags: 0x08, payload: Data([reason.rawValue]))
            connection.send(content: f, completion: .contentProcessed { _ in })

        case .dropCarrierAfterAccept:
            connection.cancel()
        }
    }

    static func encodeFrame(streamID: UInt32, flags: UInt8, payload: Data) -> Data {
        let len = payload.count
        var header = Data(capacity: 8 + len)
        header.append(UInt8((streamID >> 24) & 0xff))
        header.append(UInt8((streamID >> 16) & 0xff))
        header.append(UInt8((streamID >> 8) & 0xff))
        header.append(UInt8(streamID & 0xff))
        header.append(flags)
        header.append(UInt8((len >> 16) & 0xff))
        header.append(UInt8((len >> 8) & 0xff))
        header.append(UInt8(len & 0xff))
        header.append(payload)
        return header
    }

    private static func parseHTTPRequest(_ data: Data) -> (String, String, [(String, String)], Data) {
        let marker = Data("\r\n\r\n".utf8)
        guard let range = data.range(of: marker),
              let headStr = String(data: data[..<range.lowerBound], encoding: .utf8) else {
            return ("GET", "/", [], Data())
        }
        let lines = headStr.components(separatedBy: "\r\n")
        let reqParts = (lines.first ?? "GET / HTTP/1.1").split(separator: " ")
        let method = reqParts.count > 0 ? String(reqParts[0]) : "GET"
        let path = reqParts.count > 1 ? String(reqParts[1]) : "/"
        var headers: [(String, String)] = []
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let name = line[..<colon].trimmingCharacters(in: .whitespaces)
                let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers.append((name, val))
            }
        }
        let body = Data(data[range.upperBound...])
        return (method, path, headers, body)
    }

    private final class MuxConnectionState: @unchecked Sendable {
        weak var peer: TestLocalSPLPeer?
        let connection: NWConnection
        var buffer = Data()
        var streams: [UInt32: Data] = [:]

        init(peer: TestLocalSPLPeer, connection: NWConnection) {
            self.peer = peer
            self.connection = connection
        }

        func readLoop() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
                guard let self else { return }
                if let data, !data.isEmpty {
                    self.buffer.append(data)
                    self.drainFrames()
                }
                if error != nil || isComplete {
                    self.connection.cancel()
                    return
                }
                self.readLoop()
            }
        }

        private func drainFrames() {
            while buffer.count >= 8 {
                let sid = (UInt32(buffer[buffer.startIndex]) << 24)
                    | (UInt32(buffer[buffer.startIndex + 1]) << 16)
                    | (UInt32(buffer[buffer.startIndex + 2]) << 8)
                    | UInt32(buffer[buffer.startIndex + 3])
                let flags = buffer[buffer.startIndex + 4]
                let len = (Int(buffer[buffer.startIndex + 5]) << 16)
                    | (Int(buffer[buffer.startIndex + 6]) << 8)
                    | Int(buffer[buffer.startIndex + 7])
                guard buffer.count >= 8 + len else { break }
                let payload = Data(buffer[(buffer.startIndex + 8)..<(buffer.startIndex + 8 + len)])
                buffer.removeFirst(8 + len)

                if sid == 0 && (flags & 0x20) != 0 {
                    // PING -> PONG with identical 8-byte nonce.
                    let pong = TestLocalSPLPeer.encodeFrame(streamID: 0, flags: 0x40, payload: payload)
                    connection.send(content: pong, completion: .contentProcessed { _ in })
                    continue
                }
                if (flags & 0x08) != 0 {
                    // RESET
                    streams.removeValue(forKey: sid)
                    continue
                }
                if (flags & 0x01) != 0 {
                    streams[sid] = Data()
                }
                if (flags & 0x02) != 0 {
                    streams[sid, default: Data()].append(payload)
                    let total = streams[sid]?.count ?? 0
                    if peer?.notifyStreamData(streamID: sid, totalBytes: total, connection: connection) == true {
                        streams.removeValue(forKey: sid)
                        continue
                    }
                }
                if (flags & 0x04) != 0 {
                    let req = streams.removeValue(forKey: sid) ?? Data()
                    peer?.handleStream(streamID: sid, rawRequest: req, connection: connection)
                }
            }
        }
    }

    // MARK: - Ephemeral P-256 Test PKI Generator (via system openssl + SecPKCS12Import)

    private static let pkcs12ImportLock = NSLock()

    /// A P-256 private key, as PKCS#8 PEM, that never starts with a zero byte.
    // why: LibreSSL (/usr/bin/openssl) drops a leading zero byte when it writes the key, and
    // SecPKCS12Import then reports success but returns no identity. That was 1 key in 256.
    private static func makePrivateKeyPEM() -> String {
        var key = P256.Signing.PrivateKey()
        while key.rawRepresentation.first == 0 { key = P256.Signing.PrivateKey() }
        return key.pemRepresentation
    }

    static func makeCertBundle() throws -> CertBundle {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("spl-test-pki-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let opensslPath = FileManager.default.isExecutableFile(atPath: "/usr/bin/openssl")
            ? "/usr/bin/openssl"
            : "/opt/homebrew/bin/openssl"

        func run(_ args: [String]) throws {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: opensslPath)
            proc.arguments = args
            proc.currentDirectoryURL = dir
            let errPipe = Pipe()
            proc.standardError = errPipe
            proc.standardOutput = Pipe()
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else {
                let msg = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                throw NSError(domain: "TestLocalSPLPeer", code: Int(proc.terminationStatus), userInfo: [NSLocalizedDescriptionKey: msg])
            }
        }

        // Write SAN / EKU config and extension files (portable across LibreSSL and OpenSSL 3).
        let uniqueTag = UUID().uuidString.prefix(8)
        let caCfg = """
        [req]
        distinguished_name = dn
        x509_extensions = v3_ca
        prompt = no
        [dn]
        CN = solstone-test-ca-\(uniqueTag)
        [v3_ca]
        basicConstraints=critical,CA:TRUE
        keyUsage=critical,keyCertSign,cRLSign
        """
        let srvExt = "[v3_srv]\nbasicConstraints=CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=serverAuth\nsubjectAltName=IP:127.0.0.1,DNS:localhost\n"
        let cliExt = "[v3_cli]\nbasicConstraints=CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=clientAuth\n"
        try caCfg.write(to: dir.appendingPathComponent("ca.cnf"), atomically: true, encoding: .utf8)
        try srvExt.write(to: dir.appendingPathComponent("srv.ext"), atomically: true, encoding: .utf8)
        try cliExt.write(to: dir.appendingPathComponent("cli.ext"), atomically: true, encoding: .utf8)

        for name in ["ca", "srv", "cli"] {
            try Self.makePrivateKeyPEM().write(to: dir.appendingPathComponent("\(name).key.pem"), atomically: true, encoding: .utf8)
        }

        // Self-signed CA cert.
        try run(["req", "-new", "-x509", "-sha256", "-key", "ca.key.pem", "-out", "ca.crt.pem", "-days", "2", "-config", "ca.cnf"])

        // Server cert signed by CA.
        try run(["req", "-new", "-sha256", "-key", "srv.key.pem", "-out", "srv.csr.pem", "-subj", "/CN=solstone-test-srv-\(uniqueTag)"])
        try run(["x509", "-req", "-sha256", "-in", "srv.csr.pem", "-CA", "ca.crt.pem", "-CAkey", "ca.key.pem", "-CAcreateserial", "-out", "srv.crt.pem", "-days", "2", "-extfile", "srv.ext", "-extensions", "v3_srv"])

        // Client cert signed by CA.
        try run(["req", "-new", "-sha256", "-key", "cli.key.pem", "-out", "cli.csr.pem", "-subj", "/CN=solstone-test-client-\(uniqueTag)"])
        try run(["x509", "-req", "-sha256", "-in", "cli.csr.pem", "-CA", "ca.crt.pem", "-CAkey", "ca.key.pem", "-CAcreateserial", "-out", "cli.crt.pem", "-days", "2", "-extfile", "cli.ext", "-extensions", "v3_cli"])

        // Export server PKCS#12 for SecPKCS12Import (try -legacy first for OpenSSL 3, fallback for LibreSSL).
        do {
            try run(["pkcs12", "-export", "-legacy", "-in", "srv.crt.pem", "-inkey", "srv.key.pem", "-certfile", "ca.crt.pem", "-out", "srv.p12", "-passout", "pass:testpass"])
        } catch {
            try run(["pkcs12", "-export", "-in", "srv.crt.pem", "-inkey", "srv.key.pem", "-certfile", "ca.crt.pem", "-out", "srv.p12", "-passout", "pass:testpass"])
        }

        let caCertPEM = try String(contentsOf: dir.appendingPathComponent("ca.crt.pem"), encoding: .utf8)
        let serverCertPEM = try String(contentsOf: dir.appendingPathComponent("srv.crt.pem"), encoding: .utf8)
        let serverKeyPEM = try String(contentsOf: dir.appendingPathComponent("srv.key.pem"), encoding: .utf8)
        let clientCertPEM = try String(contentsOf: dir.appendingPathComponent("cli.crt.pem"), encoding: .utf8)
        let clientKeyPEM = try String(contentsOf: dir.appendingPathComponent("cli.key.pem"), encoding: .utf8)
        let p12Data = try Data(contentsOf: dir.appendingPathComponent("srv.p12"))

        var rawItems: CFArray?
        let options: [String: Any] = [kSecImportExportPassphrase as String: "testpass"]
        let status = Self.pkcs12ImportLock.withLock {
            SecPKCS12Import(p12Data as CFData, options as CFDictionary, &rawItems)
        }
        guard status == errSecSuccess,
              let dicts = rawItems as? [[String: Any]],
              let first = dicts.first,
              let secId = first[kSecImportItemIdentity as String] else {
            throw NSError(domain: "TestLocalSPLPeer", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "SecPKCS12Import gave no identity, status \(status)"])
        }
        let identityRef = secId as! SecIdentity
        let caCerts = try CertChain.certificates(fromPEM: caCertPEM)
        guard let wrapped = sec_identity_create_with_certificates(identityRef, caCerts as CFArray)
                ?? sec_identity_create(identityRef) else {
            throw NSError(domain: "TestLocalSPLPeer", code: -1, userInfo: [NSLocalizedDescriptionKey: "sec_identity_create failed"])
        }

        let instanceID = try CertChain.journalID(ofCAChainPEM: caCertPEM)
        let clientCert = try CertChain.certificates(fromPEM: clientCertPEM)[0]
        let clientFP = "sha256:" + CertChain.sha256Fingerprint(of: clientCert)

        return CertBundle(
            caCertPEM: caCertPEM,
            serverCertPEM: serverCertPEM,
            serverKeyPEM: serverKeyPEM,
            clientCertPEM: clientCertPEM,
            clientKeyPEM: clientKeyPEM,
            instanceID: instanceID,
            clientFingerprint: clientFP,
            serverIdentity: wrapped
        )
    }

    static func makeStoredPairing(
        bundle: CertBundle,
        directPort: Int,
        relayEndpoint: String = "https://127.0.0.1:1",
        relayEnrollment: RelayEnrollment = .unavailable
    ) -> StoredPairing {
        StoredPairing(
            instanceID: bundle.instanceID,
            homeLabel: "test-journal",
            relayEndpoint: relayEndpoint,
            fingerprint: bundle.clientFingerprint,
            clientCertPEM: bundle.clientCertPEM,
            clientKeyPEM: bundle.clientKeyPEM,
            caChainPEM: bundle.caCertPEM,
            relayEnrollment: relayEnrollment,
            localEndpoints: [LocalEndpoint(host: "127.0.0.1", port: directPort, scope: "loopback")],
            pairedAt: Date(timeIntervalSince1970: 1_765_000_000)
        )
    }

    /// Raw loopback TCP HTTP helper returning full response bytes.
    static func rawLoopbackHTTP(port: UInt16, rawRequest: String, timeoutSec: Int = 5) throws -> Data {
        try rawLoopbackHTTPBytes(port: port, rawRequest: Data(rawRequest.utf8), timeoutSec: timeoutSec)
    }

    /// Raw loopback TCP HTTP helper sending arbitrary binary request bytes (e.g. >256 KiB upload bodies).
    static func rawLoopbackHTTPBytes(port: UInt16, rawRequest: Data, timeoutSec: Int = 5) throws -> Data {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw NSError(domain: "TestLocalSPLPeer", code: Int(errno)) }
        defer { Darwin.close(fd) }
        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: timeoutSec, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard rc == 0 else { throw NSError(domain: "TestLocalSPLPeer", code: Int(errno)) }
        rawRequest.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < raw.count {
                let n = Darwin.send(fd, base.advanced(by: sent), raw.count - sent, 0)
                guard n > 0 else { break }
                sent += n
            }
        }
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 16384)
        while true {
            let n = Darwin.recv(fd, &buf, buf.count, 0)
            if n > 0 {
                out.append(buf, count: n)
            } else {
                break
            }
        }
        return out
    }
}
