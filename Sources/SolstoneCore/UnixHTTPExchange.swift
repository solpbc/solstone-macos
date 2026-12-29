// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import Network

/// What the exchange needs from its connection, so a test can set the order events arrive in.
protocol UnixExchangeConnection: AnyObject {
    var stateUpdateHandler: (@Sendable (NWConnection.State) -> Void)? { get set }
    func start(queue: DispatchQueue)
    func send(_ content: Data, completion: @escaping @Sendable (NWError?) -> Void)
    func receive(_ completion: @escaping @Sendable (Data?, Bool, NWError?) -> Void)
    func cancel()
}

private final class NWUnixExchangeConnection: UnixExchangeConnection {
    let connection: NWConnection
    init(socket: String) { connection = NWConnection(to: .unix(path: socket), using: .tcp) }
    var stateUpdateHandler: (@Sendable (NWConnection.State) -> Void)? {
        get { connection.stateUpdateHandler }
        set { connection.stateUpdateHandler = newValue }
    }
    func start(queue: DispatchQueue) { connection.start(queue: queue) }
    func send(_ content: Data, completion: @escaping @Sendable (NWError?) -> Void) {
        connection.send(content: content, completion: .contentProcessed(completion))
    }
    func receive(_ completion: @escaping @Sendable (Data?, Bool, NWError?) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, complete, error in
            completion(data, complete, error)
        }
    }
    func cancel() { connection.cancel() }
}

public enum JournalSocketError: Error {
    case unavailable, invalidResponse, timedOut
}

public enum JournalSocketWaiting: Sendable {
    case fail, untilDeadline
}

public func exchangeJournalHTTP(
    _ request: URLRequest, socket: String, userAgent: String, waiting: JournalSocketWaiting
) async throws -> (Data, URLResponse) {
    try await UnixHTTPExchange(
        connection: NWUnixExchangeConnection(socket: socket), request: request, userAgent: userAgent, waiting: waiting
    ).run()
}

/// All mutable exchange state is confined to queue. Cancellation and the deadline use it too.
final class UnixHTTPExchange: @unchecked Sendable {
    let connection: any UnixExchangeConnection
    let request: URLRequest
    let userAgent: String
    let waiting: JournalSocketWaiting
    let queue = DispatchQueue(label: "journal.local-http")
    var continuation: CheckedContinuation<(Data, URLResponse), any Error>?
    var buffer = Data()
    var cancelled = false
    var deadline: DispatchWorkItem?
    var requestSent = false
    var receiving = false

    init(connection: any UnixExchangeConnection, request: URLRequest, userAgent: String, waiting: JournalSocketWaiting) {
        self.connection = connection
        self.request = request
        self.userAgent = userAgent
        self.waiting = waiting
    }

    func run() async throws -> (Data, URLResponse) {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { self.start(continuation) }
            }
        } onCancel: {
            queue.async {
                self.cancelled = true
                self.finish(.failure(CancellationError()))
            }
        }
    }

    private func start(_ continuation: CheckedContinuation<(Data, URLResponse), any Error>) {
        self.continuation = continuation
        if cancelled { finish(.failure(CancellationError())); return }
        let timeout = DispatchWorkItem { self.finish(.failure(JournalSocketError.timedOut)) }
        deadline = timeout
        queue.asyncAfter(deadline: .now() + min(max(request.timeoutInterval, 1), 30), execute: timeout)
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: self.send()
            case .waiting where self.waiting == .fail: self.finish(.failure(JournalSocketError.unavailable))
            // Once the request is out, .failed is how this socket reports the journal's close, and it can
            // arrive ahead of the answer it follows, or ahead of the send's own completion, which may then
            // never come. A receive decides either way; the deadline stands behind it.
            case .failed:
                if self.requestSent { self.startReceive() }
                else { self.finish(.failure(JournalSocketError.unavailable)) }
            default: break
            }
        }
        connection.start(queue: queue)
    }

    private func send() {
        guard let url = request.url else { finish(.failure(JournalSocketError.unavailable)); return }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        let target = (components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath) +
            (components.percentEncodedQuery.map { "?" + $0 } ?? "")
        let body = request.httpBody ?? Data()
        var head = "\(request.httpMethod ?? "GET") \(target) HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\nUser-Agent: \(userAgent)\r\nContent-Length: \(body.count)\r\n"
        for (key, value) in request.allHTTPHeaderFields ?? [:] {
            guard !["host", "connection", "content-length", "transfer-encoding", "user-agent"].contains(key.lowercased()) else { continue }
            guard !key.contains("\r"), !key.contains("\n"), !value.contains("\r"), !value.contains("\n") else {
                finish(.failure(JournalSocketError.invalidResponse)); return
            }
            head += "\(key): \(value)\r\n"
        }
        head += "\r\n"
        requestSent = true
        connection.send(Data(head.utf8) + body) { error in
            if error != nil, !self.receiving { self.finish(.failure(JournalSocketError.unavailable)) }
            else { self.startReceive() }
        }
    }

    private func startReceive() {
        guard !receiving else { return }
        receiving = true
        receive()
    }

    private func receive() {
        connection.receive { data, complete, error in
            guard self.continuation != nil else { return }
            if let data { self.buffer.append(data) }
            do {
                if let parsed = try JournalHTTPFraming.parse(self.buffer, url: self.request.url!, method: self.request.httpMethod ?? "GET") {
                    self.finish(.success(parsed)); return
                }
                if complete || error != nil {
                    // Nothing at all came back: the journal is not answering, which is not a bad answer.
                    self.finish(.failure(self.buffer.isEmpty ? JournalSocketError.unavailable : JournalSocketError.invalidResponse))
                    return
                }
                self.receive()
            } catch { self.finish(.failure(error)) }
        }
    }

    private func finish(_ result: Result<(Data, URLResponse), any Error>) {
        guard let continuation else { return }
        self.continuation = nil
        deadline?.cancel()
        deadline = nil
        connection.stateUpdateHandler = nil
        connection.cancel()
        continuation.resume(with: result)
    }
}

/// A complete frame wins over an EOF/Network error delivered with the final bytes.
enum JournalHTTPFraming {
    private static let framingHeaders: Set<String> = ["content-length", "transfer-encoding"]

    static func parse(_ bytes: Data, url: URL, method: String = "GET") throws -> (Data, URLResponse)? {
        let boundary = Data("\r\n\r\n".utf8)
        guard bytes.count <= 16 * 1024 * 1024 else { throw JournalSocketError.invalidResponse }
        guard let end = bytes.range(of: boundary) else {
            if bytes.count > 65536 { throw JournalSocketError.invalidResponse }
            return nil
        }
        guard end.lowerBound <= 65536,
              let head = String(data: bytes[..<end.lowerBound], encoding: .utf8) else { throw JournalSocketError.invalidResponse }
        let lines = head.components(separatedBy: "\r\n")
        let status = lines[0].split(separator: " ")
        guard status.count >= 2, ["HTTP/1.0", "HTTP/1.1"].contains(String(status[0])), let code = Int(status[1]),
              (100...599).contains(code) else { throw JournalSocketError.invalidResponse }
        if (100..<200).contains(code), code != 101 {
            return try parse(bytes.subdata(in: end.upperBound..<bytes.count), url: url, method: method)
        }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { throw JournalSocketError.invalidResponse }
            let key = line[..<colon].lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { throw JournalSocketError.invalidResponse }
            if let existing = headers[key] {
                // A repeated list header reads as one comma-joined value (RFC 9110). A repeated framing header is a broken message.
                guard !framingHeaders.contains(key) else { throw JournalSocketError.invalidResponse }
                headers[key] = existing + ", " + value
            } else {
                headers[key] = value
            }
        }
        guard let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: headers) else {
            throw JournalSocketError.invalidResponse
        }
        if method == "HEAD" || code == 204 || code == 304 { return (Data(), response) }
        let start = end.upperBound
        if let transfer = headers["transfer-encoding"] {
            guard transfer.lowercased() == "chunked", headers["content-length"] == nil else { throw JournalSocketError.invalidResponse }
            var offset = start
            var body = Data()
            while true {
                guard let line = bytes.range(of: Data("\r\n".utf8), in: offset..<bytes.count) else { return nil }
                let text = String(decoding: bytes[offset..<line.lowerBound], as: UTF8.self)
                guard let token = text.split(separator: ";", maxSplits: 1).first,
                      let chunk = Int(token, radix: 16), chunk >= 0,
                      chunk <= 16 * 1024 * 1024 - body.count else { throw JournalSocketError.invalidResponse }
                offset = line.upperBound
                if chunk == 0 {
                    if bytes.count >= offset + 2, bytes[offset..<offset+2] == Data("\r\n".utf8) { return (body, response) }
                    guard bytes.range(of: boundary, in: offset..<bytes.count) != nil else { return nil }
                    return (body, response)
                }
                guard bytes.count - offset >= chunk + 2 else { return nil }
                guard bytes[offset+chunk..<offset+chunk+2] == Data("\r\n".utf8) else { throw JournalSocketError.invalidResponse }
                body.append(bytes[offset..<offset+chunk])
                offset += chunk + 2
            }
        }
        guard let value = headers["content-length"], let length = Int(value), length >= 0,
              length <= 16 * 1024 * 1024 else { throw JournalSocketError.invalidResponse }
        guard bytes.count - start >= length else { return nil }
        return (bytes.subdata(in: start..<start+length), response)
    }
}
