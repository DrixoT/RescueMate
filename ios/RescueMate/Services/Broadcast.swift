import Foundation

/// Fans one value out to any number of `AsyncStream`s. With `replaysLatest`, a new stream starts with the
/// last value sent, which suits states; without it, only values sent later arrive, which suits events.
final class Broadcast<Value: Sendable> {
    private(set) var latest: Value?
    private let replaysLatest: Bool
    private var continuations: [UUID: AsyncStream<Value>.Continuation] = [:]

    init(_ initial: Value? = nil, replaysLatest: Bool = true) {
        latest = initial
        self.replaysLatest = replaysLatest
    }

    func stream() -> AsyncStream<Value> {
        let (stream, continuation) = AsyncStream.makeStream(of: Value.self)
        let id = UUID()
        if replaysLatest, let latest { continuation.yield(latest) }
        continuations[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.continuations[id] = nil }
        }
        return stream
    }

    func send(_ value: Value) {
        latest = value
        for continuation in continuations.values { continuation.yield(value) }
    }
}
