import Foundation

// The emergency state machine: `state + input -> (state, [effect])`. No clock, no I/O, no randomness;
// every time comes in on an input and every side effect goes out as data for the coordinator to run.
//
// Dead-man switch. iOS will not run a suspended app when its countdown ends, so the phone cannot be the
// only thing that sends the alert.
//  1. On trigger the app arms the backend with the deadline (`arm`). The coordinator adds the circle, the
//     location and the medical summary to the request. From then on the backend alerts at the deadline
//     unless it hears otherwise.
//  2. "I'm OK" before the deadline cancels (`cancelRemote`). At or after the deadline the deadline has won:
//     the same gesture marks the user safe, which tells the circle (`resolveRemote`). After the deadline the
//     user can only mark themselves safe.
//  3. Every remote call is retried with backoff (2, 4, 8, 16, then every 30 s) until it is acknowledged,
//     including cancel and resolve, so a false alarm cancelled offline still reaches the backend.
//  4. If the backend has not acknowledged the current deadline when alerting starts, the machine keeps
//     retrying and `canFallBackToDirectCall` is true, so the screen offers "Call <first contact>" and a
//     pre-filled message the user sends themselves.
//  5. `arm` is an idempotent upsert keyed by event id: retries re-send it with the deadline that applies
//     now, and a deadline in the past means "alert now".
// A second trigger while one is active is ignored. A snapshot restored after its deadline goes straight
// to alerting.

/// How far the backend has acknowledged the current step of an emergency.
public enum RemoteStatus: Codable, Sendable, Equatable {
    /// A call is in flight with no answer yet.
    case pending
    /// The backend has the current deadline (countdown, alerting) or the resolution (resolved).
    case confirmed
    /// The last `attempts` calls failed; a retry is scheduled.
    case failing(attempts: Int, reason: String)

    var failures: Int {
        if case .failing(let attempts, _) = self { attempts } else { 0 }
    }
}

public enum EmergencyState: Codable, Sendable, Equatable {
    case idle
    case countdown(EmergencyEvent, deadline: Date, remote: RemoteStatus)
    /// `since` is when alerting began: the deadline, or the moment the user chose "Alert now".
    case alerting(EmergencyEvent, attempts: [ContactAttempt], since: Date, remote: RemoteStatus)
    case resolved(EmergencyEvent, outcome: EmergencyOutcome, at: Date, remote: RemoteStatus)

    public var event: EmergencyEvent? {
        switch self {
        case .idle: nil
        case .countdown(let e, _, _), .alerting(let e, _, _, _), .resolved(let e, _, _, _): e
        }
    }

    public var isIdle: Bool { self == .idle }

    /// The screen should offer a direct call and message: the circle is due to be alerted but the backend
    /// has not acknowledged it.
    public var canFallBackToDirectCall: Bool {
        if case .alerting(_, _, _, let remote) = self { remote != .confirmed } else { false }
    }
}

/// What the backend needs to alert the circle at `deadline`.
public struct ArmRequest: Codable, Sendable, Equatable {
    public var eventID: String
    public var kind: TriggerKind
    public var triggeredAt: Date
    public var deadline: Date
    public var location: Coordinate?

    public init(event: EmergencyEvent, deadline: Date) {
        eventID = event.id
        kind = event.kind
        triggeredAt = event.triggeredAt
        self.deadline = deadline
        location = event.location
    }
}

public struct EmergencyMachine: Sendable {
    public enum Input: Sendable, Equatable {
        case trigger(TriggerKind, id: String, at: Date, location: Coordinate?)
        case userIsOK(at: Date)
        case alertNow(at: Date)
        case deadlineReached(at: Date)
        /// The backend accepted `arm` or `alertNowRemote` for this event.
        case armed(eventID: String)
        case armFailed(eventID: String, reason: String)
        /// `alertNowRemote`, `cancelRemote` or `resolveRemote` failed.
        case dispatchFailed(eventID: String, reason: String)
        /// The backend accepted `cancelRemote` or `resolveRemote`.
        case resolutionDelivered(eventID: String)
        /// A `retryDispatch` delay has passed.
        case retryDue(eventID: String)
        case attemptsUpdated(eventID: String, [ContactAttempt], at: Date)
        case markSafe(at: Date)
        /// The user has read the resolved screen.
        case dismiss
        case restored(EmergencyState, now: Date)

        var eventID: String? {
            switch self {
            case .armed(let id), .armFailed(let id, _), .dispatchFailed(let id, _), .resolutionDelivered(let id),
                 .retryDue(let id), .attemptsUpdated(let id, _, _): id
            default: nil
            }
        }
    }

    public enum Effect: Sendable, Equatable {
        case arm(ArmRequest)
        case cancelRemote(eventID: String)
        case alertNowRemote(eventID: String)
        case resolveRemote(eventID: String, EmergencyOutcome)
        case scheduleDeadlineNotification(at: Date)
        case cancelNotifications
        case startLocationTracking
        case stopLocationTracking
        /// Always first when the state changed, so a crash after it loses nothing.
        case persist(EmergencyState)
        /// Add to history.
        case archive(EmergencyRecord)
        /// After `after`, send `.retryDue(eventID)`.
        case retryDispatch(eventID: String, after: Duration)
        case log(String)
    }

    /// Seconds between trigger and alerting.
    public var countdown: TimeInterval

    public init(countdown: TimeInterval = 60) {
        self.countdown = countdown
    }

    /// 2, 4, 8, 16, then 30 seconds.
    public static func retryDelay(afterFailures failures: Int) -> Duration {
        .seconds(min(1 << min(max(failures, 1), 5), 30))
    }

    public func reduce(_ state: EmergencyState, _ input: Input) -> (state: EmergencyState, effects: [Effect]) {
        var (next, effects) = transition(state, input)
        if next != state { effects.insert(.persist(next), at: 0) }
        return (next, effects)
    }

    private func transition(_ state: EmergencyState, _ input: Input) -> (EmergencyState, [Effect]) {
        if let id = input.eventID, id != state.event?.id { return (state, []) } // a late answer about another event
        switch (state, input) {
        // MARK: Trigger
        case (.idle, .trigger(let kind, let id, let at, let location)),
             (.resolved, .trigger(let kind, let id, let at, let location)):
            guard kind != .incoming else { return (state, [.log("Ignored an incoming alert as a trigger.")]) }
            // ponytail: a resolution still being retried is dropped here; a durable outbox would keep it.
            let event = EmergencyEvent(id: id, kind: kind, triggeredAt: at, location: location)
            let deadline = at.addingTimeInterval(countdown)
            return (.countdown(event, deadline: deadline, remote: .pending),
                    [.arm(ArmRequest(event: event, deadline: deadline)),
                     .scheduleDeadlineNotification(at: deadline),
                     .startLocationTracking])
        case (_, .trigger(let kind, _, _, _)):
            return (state, [.log("Ignored a \(kind.rawValue) trigger: an emergency is already active.")])

        // MARK: Countdown
        case (.countdown(let event, let deadline, _), .userIsOK(let at)),
             (.countdown(let event, let deadline, _), .markSafe(let at)):
            return resolve(event, at < deadline ? .cancelled : .markedSafe, at: at, attempts: [])
        case (.countdown(let event, let deadline, let remote), .alertNow(let at)):
            return startAlerting(event, deadline: deadline, remote: remote, since: min(at, deadline))
        case (.countdown(let event, let deadline, let remote), .deadlineReached(let at)):
            guard at >= deadline else { return (state, []) }
            return startAlerting(event, deadline: deadline, remote: remote, since: deadline)
        case (.countdown(let event, let deadline, _), .attemptsUpdated(_, let attempts, let at))
            where !attempts.isEmpty:
            // The backend's clock reached the deadline first; it is already alerting.
            return (.alerting(event, attempts: attempts, since: min(at, deadline), remote: .confirmed),
                    [.cancelNotifications])
        case (.countdown(let event, let deadline, _), .armed(_)):
            return (.countdown(event, deadline: deadline, remote: .confirmed), [])
        case (.countdown(let event, let deadline, let remote), .armFailed(_, let reason)),
             (.countdown(let event, let deadline, let remote), .dispatchFailed(_, let reason)):
            let failing = RemoteStatus.failing(attempts: remote.failures + 1, reason: reason)
            return (.countdown(event, deadline: deadline, remote: failing), retry(event, failing))
        case (.countdown(let event, let deadline, .failing), .retryDue(_)):
            return (state, [.arm(ArmRequest(event: event, deadline: deadline))])

        // MARK: Alerting
        case (.alerting(let event, let attempts, _, _), .userIsOK(let at)),
             (.alerting(let event, let attempts, _, _), .markSafe(let at)):
            return resolve(event, .markedSafe, at: at, attempts: attempts)
        case (.alerting(let event, _, let since, _), .attemptsUpdated(_, let attempts, _)):
            return (.alerting(event, attempts: attempts, since: since, remote: .confirmed), [])
        case (.alerting(let event, let attempts, let since, _), .armed(_)):
            return (.alerting(event, attempts: attempts, since: since, remote: .confirmed), [])
        case (.alerting(let event, let attempts, let since, let remote), .armFailed(_, let reason)),
             (.alerting(let event, let attempts, let since, let remote), .dispatchFailed(_, let reason)):
            let failing = RemoteStatus.failing(attempts: remote.failures + 1, reason: reason)
            return (.alerting(event, attempts: attempts, since: since, remote: failing), retry(event, failing))
        case (.alerting(let event, _, let since, .failing), .retryDue(_)):
            return (state, [.arm(ArmRequest(event: event, deadline: since))])

        // MARK: Resolved
        case (.resolved(let event, let outcome, let at, _), .resolutionDelivered(_)):
            return (.resolved(event, outcome: outcome, at: at, remote: .confirmed), [])
        case (.resolved(let event, let outcome, let at, let remote), .dispatchFailed(_, let reason)):
            let failing = RemoteStatus.failing(attempts: remote.failures + 1, reason: reason)
            return (.resolved(event, outcome: outcome, at: at, remote: failing), retry(event, failing))
        case (.resolved(let event, let outcome, _, .failing), .retryDue(_)):
            return (state, [resolution(event, outcome)])
        case (.resolved(let event, let outcome, _, let remote), .dismiss):
            guard remote != .confirmed else { return (.idle, []) }
            // ponytail: one last best-effort send; an undelivered resolution is only retried while its screen is up.
            return (.idle, [resolution(event, outcome),
                            .log("Dismissed before the backend acknowledged the \(outcome.rawValue) resolution.")])

        // MARK: Restore (launch)
        case (.idle, .restored(let snapshot, let now)):
            return restore(snapshot, now: now)

        default:
            return (state, [])
        }
    }

    private func startAlerting(_ event: EmergencyEvent, deadline: Date, remote: RemoteStatus,
                               since: Date) -> (EmergencyState, [Effect]) {
        var remote = remote
        var effects: [Effect] = [.cancelNotifications]
        switch remote {
        case .confirmed where since < deadline:
            effects.append(.alertNowRemote(eventID: event.id))
            remote = .pending
        case .confirmed:
            break // The backend holds this deadline and alerts on its own.
        case .pending, .failing:
            effects.append(.arm(ArmRequest(event: event, deadline: since)))
        }
        return (.alerting(event, attempts: [], since: since, remote: remote), effects)
    }

    private func resolve(_ event: EmergencyEvent, _ outcome: EmergencyOutcome, at: Date,
                         attempts: [ContactAttempt]) -> (EmergencyState, [Effect]) {
        (.resolved(event, outcome: outcome, at: at, remote: .pending),
         [resolution(event, outcome),
          .cancelNotifications,
          .stopLocationTracking,
          .archive(EmergencyRecord(event: event, outcome: outcome, resolvedAt: at, attempts: attempts))])
    }

    private func resolution(_ event: EmergencyEvent, _ outcome: EmergencyOutcome) -> Effect {
        outcome == .cancelled ? .cancelRemote(eventID: event.id) : .resolveRemote(eventID: event.id, outcome)
    }

    private func retry(_ event: EmergencyEvent, _ failing: RemoteStatus) -> [Effect] {
        guard case .failing(let attempts, let reason) = failing else { return [] }
        return [.retryDispatch(eventID: event.id, after: Self.retryDelay(afterFailures: attempts)),
                .log("Backend call failed (\(attempts)): \(reason)")]
    }

    private func restore(_ snapshot: EmergencyState, now: Date) -> (EmergencyState, [Effect]) {
        switch snapshot {
        case .idle:
            return (.idle, [])
        case .countdown(let event, let deadline, let remote):
            guard now < deadline else {
                let (state, effects) = startAlerting(event, deadline: deadline, remote: remote, since: deadline)
                return (state, effects + [.startLocationTracking])
            }
            let rearm: [Effect] = remote == .confirmed ? [] : [.arm(ArmRequest(event: event, deadline: deadline))]
            return (snapshot, rearm + [.scheduleDeadlineNotification(at: deadline), .startLocationTracking])
        case .alerting(let event, _, let since, let remote):
            let rearm: [Effect] = remote == .confirmed ? [] : [.arm(ArmRequest(event: event, deadline: since))]
            return (snapshot, rearm + [.startLocationTracking])
        case .resolved(let event, let outcome, _, let remote):
            return remote == .confirmed ? (.idle, []) : (snapshot, [resolution(event, outcome)])
        }
    }
}
