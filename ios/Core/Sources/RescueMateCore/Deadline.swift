import Synchronization

/// Runs `work` and returns what it returns or throws, or throws `timeout()` once `seconds` have passed, whichever
/// comes first. It returns at the deadline even when `work` never finishes or ignores cancellation (a Firebase
/// write queued offline waits for the server and does not stop when cancelled): `work` is then cancelled and
/// abandoned, possibly still running, and whatever it later returns is dropped. Giving up the wait undoes
/// nothing `work` sent: a write it started may still land. A cancelled caller returns at once the same way.
public func withDeadline<T: Sendable>(seconds: Double, orThrow timeout: @autoclosure @escaping @Sendable () -> any Error,
                                      _ work: @escaping @Sendable () async throws -> T) async throws -> T {
    let race = Race<T>()
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
            race.start(continuation)
            race.add(Task {
                do { race.finish(.success(try await work())) } catch { race.finish(.failure(error)) }
            })
            race.add(Task {
                try? await Task.sleep(for: .seconds(seconds))
                race.finish(.failure(timeout()))
            })
        }
    } onCancel: {
        race.finish(.failure(CancellationError()))
    }
}

/// The first outcome wins and resumes the waiting caller exactly once, whichever arrives first: the caller's
/// continuation or the outcome (a cancellation can come before the continuation exists).
private final class Race<T: Sendable>: Sendable {
    private struct State {
        var continuation: CheckedContinuation<T, any Error>?
        var outcome: Result<T, any Error>?
        var tasks: [Task<Void, Never>] = []
    }

    private let state = Mutex(State())

    func start(_ continuation: CheckedContinuation<T, any Error>) {
        let outcome: Result<T, any Error>? = state.withLock { state in
            if state.outcome == nil { state.continuation = continuation }
            return state.outcome
        }
        if let outcome { continuation.resume(with: outcome) }
    }

    func add(_ task: Task<Void, Never>) {
        let isOver = state.withLock { state in
            if state.outcome == nil { state.tasks.append(task) }
            return state.outcome != nil
        }
        if isOver { task.cancel() }
    }

    func finish(_ outcome: Result<T, any Error>) {
        let (continuation, tasks) = state.withLock { state -> (CheckedContinuation<T, any Error>?, [Task<Void, Never>]) in
            guard state.outcome == nil else { return (nil, []) }
            state.outcome = outcome
            defer {
                state.continuation = nil
                state.tasks = []
            }
            return (state.continuation, state.tasks)
        }
        for task in tasks { task.cancel() }
        continuation?.resume(with: outcome)
    }
}
