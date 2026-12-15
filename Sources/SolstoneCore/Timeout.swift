// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import os

public struct TimeoutError: Error {
    public let seconds: Double

    public init(seconds: Double) {
        self.seconds = seconds
    }
}

private final class TimeoutRaceState<T: Sendable>: @unchecked Sendable {
    private struct Storage {
        var continuation: CheckedContinuation<T, any Error>?
        var settled = false
        var operationTask: Task<Void, Never>?
        var timeoutTask: Task<Void, Never>?
    }

    private let lock = OSAllocatedUnfairLock(initialState: Storage())

    func setContinuation(_ continuation: CheckedContinuation<T, any Error>) {
        lock.withLock { state in
            state.continuation = continuation
        }
    }

    func installTasks(
        operationTask: Task<Void, Never>,
        timeoutTask: Task<Void, Never>
    ) {
        let alreadySettled = lock.withLock { state -> Bool in
            state.operationTask = operationTask
            state.timeoutTask = timeoutTask
            return state.settled
        }
        if alreadySettled {
            // Whichever task lost the race before installTasks ran gets cancelled here;
            // cancelling the already-completed winner is a harmless no-op.
            operationTask.cancel()
            timeoutTask.cancel()
        }
    }

    func finishOperation(_ result: Result<T, any Error>) {
        let (continuation, timeoutTask) = lock.withLock { state -> (CheckedContinuation<T, any Error>?, Task<Void, Never>?) in
            guard !state.settled else { return (nil, nil) }
            state.settled = true
            let cont = state.continuation
            state.continuation = nil
            return (cont, state.timeoutTask)
        }
        timeoutTask?.cancel()
        if let continuation {
            continuation.resume(with: result)
        }
    }

    func finishTimeout(seconds: Double) {
        let (continuation, operationTask) = lock.withLock { state -> (CheckedContinuation<T, any Error>?, Task<Void, Never>?) in
            guard !state.settled else { return (nil, nil) }
            state.settled = true
            let cont = state.continuation
            state.continuation = nil
            return (cont, state.operationTask)
        }
        operationTask?.cancel()
        if let continuation {
            continuation.resume(throwing: TimeoutError(seconds: seconds))
        }
    }
}

public func withTimeout<T: Sendable>(
    seconds: Double,
    operation: @Sendable @escaping () async throws -> T
) async throws -> T {
    try await withTimeout(
        seconds: seconds,
        sleep: { try await Task.sleep(for: .seconds($0)) },
        operation: operation
    )
}

internal func withTimeout<T: Sendable>(
    seconds: Double,
    sleep: @Sendable @escaping (Double) async throws -> Void,
    operation: @Sendable @escaping () async throws -> T
) async throws -> T {
    let race = TimeoutRaceState<T>()
    // Intentionally does not abort on parent Task.isCancelled: teardown callers rely on
    // withTimeout running bounded cleanup even when invoked from a cancelled task's catch path.
    return try await withCheckedThrowingContinuation { continuation in
        race.setContinuation(continuation)

        let operationTask = Task {
            do {
                let result = try await operation()
                race.finishOperation(.success(result))
            } catch {
                race.finishOperation(.failure(error))
            }
        }

        let timeoutTask = Task {
            do {
                try await sleep(seconds)
                guard !Task.isCancelled else { return }
                race.finishTimeout(seconds: seconds)
            } catch {
                // Sleep cancelled because operation finished before the deadline.
            }
        }

        race.installTasks(
            operationTask: operationTask,
            timeoutTask: timeoutTask
        )
    }
}
