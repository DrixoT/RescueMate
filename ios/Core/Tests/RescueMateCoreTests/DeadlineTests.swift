import Foundation
import Testing
@testable import RescueMateCore

/// sol 11: a bounded wait returns at its deadline even when the work never finishes or ignores cancellation.
@Suite struct BoundedWait {
    struct TimedOut: Error {}

    @Test func returnsAtTheDeadlineWhenTheWorkNeverFinishes() async {
        let started = ContinuousClock.now
        await #expect(throws: TimedOut.self) {
            try await withDeadline(seconds: 0.1, orThrow: TimedOut()) {
                // An SDK call waiting for a server that never answers, deaf to cancellation.
                await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }
            }
        }
        #expect(ContinuousClock.now - started < .seconds(2))
    }

    @Test func returnsTheWorksResultOrErrorWhenItFinishesFirst() async throws {
        #expect(try await withDeadline(seconds: 5, orThrow: TimedOut()) { 42 } == 42)
        struct Refused: Error {}
        await #expect(throws: Refused.self) {
            try await withDeadline(seconds: 5, orThrow: TimedOut()) { throw Refused() }
        }
    }

    @Test func aCancelledCallerReturnsAtOnce() async {
        let waiting = Task {
            try await withDeadline(seconds: 30, orThrow: TimedOut()) {
                await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }
            }
        }
        try? await Task.sleep(for: .milliseconds(50))
        waiting.cancel()
        let started = ContinuousClock.now
        await #expect(throws: CancellationError.self) { try await waiting.value }
        #expect(ContinuousClock.now - started < .seconds(2))
    }
}
