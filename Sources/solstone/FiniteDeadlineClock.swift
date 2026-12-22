// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import os

public final class JournalVersionRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        // Refuse all HTTP redirections; send no follow-up request.
        completionHandler(nil)
    }
}

public enum BoundedLoopbackClientError: Error, Equatable, Sendable {
    case timedOut
    case responseOversized(Int)
    case invalidResponse
    case connectionFailed
}

public enum BoundedLoopbackClient {
    public static let maxResponseBodyBytes = 64 * 1024 // 64 KiB
    public static let defaultDeadline: Duration = .seconds(15)

    /// Deployed compatibility floor for concurrent streams on one carrier.
    ///
    /// The loopback tunnel maps one remote stream to each persistent TCP
    /// connection and holds it for that connection's whole life. Installed
    /// Journals may still carry this policy, so the app-owned URLSession pools
    /// must continue to fit inside it together.
    public static let deployedJournalStreamFloor = 8

    /// Concurrent streams admitted by the current Journal policy. This is not
    /// a negotiated client capability: an older Journal can still enforce the
    /// deployed compatibility floor above.
    public static let tunnelStreamBudget = 16

    /// Persistent connections the shared loopback control pool may hold.
    public static let loopbackConnectionsPerHost = 4

    /// Persistent connections the ingest pool may hold. Kept with
    /// `loopbackConnectionsPerHost` so the sum stays inside the deployed floor.
    public static let uploadConnectionsPerHost = 2

    /// The one pool for loopback control traffic.
    ///
    /// Every caller used to take `makeSession()` as a default argument, which
    /// mints a fresh `URLSession` — and therefore a fresh connection pool — on
    /// every call, and nothing ever invalidated one. The number of pools aimed
    /// at the tunnel scaled with client instantiations while deployed Journals
    /// admitted only eight streams.
    public static let sharedSession: URLSession = makeSession()

    public static func makeSessionConfiguration(
        additionalProtocolClasses: [AnyClass]? = nil,
        additionalHeaders: [String: String]? = nil
    ) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 15
        config.connectionProxyDictionary = [:]
        // Never the platform default here: it is six per host per pool, and the
        // deployed compatibility floor is eight across every app-owned pool.
        config.httpMaximumConnectionsPerHost = loopbackConnectionsPerHost
        if let additionalProtocolClasses {
            config.protocolClasses = additionalProtocolClasses
        }
        if let additionalHeaders {
            config.httpAdditionalHeaders = additionalHeaders
        }
        return config
    }

    public static func makeSession(
        configuration: URLSessionConfiguration = makeSessionConfiguration(),
        delegate: URLSessionTaskDelegate = JournalVersionRedirectDelegate()
    ) -> URLSession {
        URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    public enum BoundedStreamOutcome: Sendable {
        case complete(data: Data, response: HTTPURLResponse)
        case oversized(response: HTTPURLResponse, bytesSeen: Int)
    }

    private final class BoundedStreamDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private struct State {
            var continuation: CheckedContinuation<BoundedStreamOutcome, any Error>?
            var response: HTTPURLResponse?
            var data = Data()
            var bytesSeen = 0
            var finished = false
            var cancelBeforeStart = false
            var task: URLSessionDataTask?
        }

        private let maxBytes: Int
        private let state: OSAllocatedUnfairLock<State>

        init(maxBytes: Int, continuation: CheckedContinuation<BoundedStreamOutcome, any Error>) {
            self.maxBytes = maxBytes
            self.state = OSAllocatedUnfairLock(initialState: State(continuation: continuation))
        }

        func attach(_ task: URLSessionDataTask) {
            let shouldCancel = state.withLock { s -> Bool in
                if s.cancelBeforeStart || s.finished {
                    return true
                }
                task.delegate = self
                s.task = task
                return false
            }
            if shouldCancel {
                task.cancel()
            } else {
                task.resume()
            }
        }

        func cancel() {
            let (task, cont) = state.withLock { s -> (URLSessionDataTask?, CheckedContinuation<BoundedStreamOutcome, any Error>?) in
                s.cancelBeforeStart = true
                let t = s.task
                s.task = nil
                if !s.finished {
                    s.finished = true
                    let c = s.continuation
                    s.continuation = nil
                    return (t, c)
                }
                return (t, nil)
            }
            task?.cancel()
            cont?.resume(throwing: CancellationError())
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            // Refuse HTTP redirects on loopback even if the caller's session has no redirect delegate.
            completionHandler(nil)
        }

        func urlSession(
            _ session: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
        ) {
            guard let http = response as? HTTPURLResponse else {
                let cont = state.withLock { s -> CheckedContinuation<BoundedStreamOutcome, any Error>? in
                    s.task = nil
                    guard !s.finished else { return nil }
                    s.finished = true
                    let c = s.continuation
                    s.continuation = nil
                    return c
                }
                completionHandler(.cancel)
                cont?.resume(throwing: BoundedLoopbackClientError.invalidResponse)
                return
            }
            let shouldCancel = state.withLock { s -> Bool in
                if s.finished { return true }
                s.response = http
                s.data.reserveCapacity(min(maxBytes, 4096))
                return false
            }
            completionHandler(shouldCancel ? .cancel : .allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            enum Action {
                case keepReading
                case cancelOnly
                case oversized(CheckedContinuation<BoundedStreamOutcome, any Error>, HTTPURLResponse, Int)
            }
            let action = state.withLock { s -> Action in
                if s.finished {
                    s.task = nil
                    return .cancelOnly
                }
                s.bytesSeen += data.count
                if s.bytesSeen > maxBytes, let http = s.response {
                    s.finished = true
                    s.task = nil
                    let cont = s.continuation
                    s.continuation = nil
                    s.data.removeAll(keepingCapacity: false)
                    if let cont {
                        return .oversized(cont, http, s.bytesSeen)
                    }
                    return .cancelOnly
                }
                s.data.append(data)
                return .keepReading
            }
            switch action {
            case .keepReading:
                break
            case .cancelOnly:
                dataTask.cancel()
            case .oversized(let cont, let http, let seen):
                dataTask.cancel()
                cont.resume(returning: .oversized(response: http, bytesSeen: seen))
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            enum Completion {
                case alreadyFinished
                case fail(CheckedContinuation<BoundedStreamOutcome, any Error>, any Error)
                case succeed(CheckedContinuation<BoundedStreamOutcome, any Error>, Data, HTTPURLResponse)
            }
            let completion = state.withLock { s -> Completion in
                s.task = nil
                guard !s.finished, let cont = s.continuation else { return .alreadyFinished }
                s.finished = true
                s.continuation = nil
                if let error {
                    return .fail(cont, error)
                }
                guard let http = s.response else {
                    return .fail(cont, BoundedLoopbackClientError.invalidResponse)
                }
                let payload = s.data
                s.data.removeAll(keepingCapacity: false)
                return .succeed(cont, payload, http)
            }
            switch completion {
            case .alreadyFinished:
                break
            case .fail(let cont, let err):
                cont.resume(throwing: err)
            case .succeed(let cont, let payload, let http):
                cont.resume(returning: .complete(data: payload, response: http))
            }
        }
    }

    public static func streamBounded(
        request: URLRequest,
        session: URLSession,
        maxBytes: Int
    ) async throws -> BoundedStreamOutcome {
        var req = request
        if req.cachePolicy == .useProtocolCachePolicy {
            req.cachePolicy = .reloadIgnoringLocalCacheData
        }
        let holder = OSAllocatedUnfairLock<(delegate: BoundedStreamDelegate?, cancelled: Bool)>(
            initialState: (nil, false)
        )
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let delegate = BoundedStreamDelegate(maxBytes: maxBytes, continuation: continuation)
                let alreadyCancelled = holder.withLock { s -> Bool in
                    s.delegate = delegate
                    return s.cancelled
                }
                if alreadyCancelled || Task.isCancelled {
                    delegate.cancel()
                    return
                }
                let task = session.dataTask(with: req)
                delegate.attach(task)
            }
        } onCancel: {
            let delegate = holder.withLock { s -> BoundedStreamDelegate? in
                s.cancelled = true
                return s.delegate
            }
            delegate?.cancel()
        }
    }

    public static func execute(
        request: URLRequest,
        session: URLSession,
        deadline: Duration = defaultDeadline,
        maxBytes: Int = maxResponseBodyBytes
    ) async throws -> (data: Data, response: HTTPURLResponse) {
        try await withTaskDeadline(deadline) {
            switch try await streamBounded(request: request, session: session, maxBytes: maxBytes) {
            case .complete(let data, let response):
                return (data: data, response: response)
            case .oversized(_, let bytesSeen):
                throw BoundedLoopbackClientError.responseOversized(bytesSeen)
            }
        }
    }

    public static func withTaskDeadline<T: Sendable>(
        _ timeout: Duration,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw BoundedLoopbackClientError.timedOut
            }

            guard let first = try await group.next() else {
                throw BoundedLoopbackClientError.timedOut
            }
            group.cancelAll()
            return first
        }
    }
}
