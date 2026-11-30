import Foundation

// The emergency state machine: `state + input -> (state, [effect])`. No clock, no I/O, no randomness;
// every time comes in on an input and every side effect goes out as data for the coordinator to run.
//
// Dead-man switch. iOS will not run a suspended app when its countdown ends, so the phone cannot be the
// only thing that sends the alert.
//  1. On trigger the app arms the backend with the deadline (`arm`): 10 s after a held SOS
//     (`manualSOSCountdown`), the person's setting after a fall or an abnormal heart rate. The coordinator adds the circle, the
//     location and the medical summary to the request. From then on the backend alerts at the deadline
//     unless it hears otherwise.
//  2. "I'm OK" before the deadline cancels (`cancelRemote`). At or after the deadline the deadline has won:
//     the same gesture marks the user safe, which tells the circle (`resolveRemote`). After the deadline the
//     user can only mark themselves safe.
//  3. Every remote call is retried with backoff (2, 4, 8, 16, then every 30 s) until it is acknowledged.
//     Cancels and all-clears go into the `outbox`, which is persisted: they survive dismissing the screen,
//     a new emergency and a relaunch, are re-sent at launch and when the network returns, and expire after
//     24 hours.
//  4. Transient failures (offline, timeout, server error) are retried; a refusal (`refused`, a stable reason
//     code) is permanent and never retried. A refused arm or alert-now leaves the state `.refused`, which
//     offers the direct call. A refused cancel or all-clear leaves the outbox (nothing more can be sent) and
//     the resolved screen shows the refusal, never "delivered". Two refusals instead switch the resolution:
//     a cancel refused as `already-alerting` becomes "marked safe" and the all-clear is sent, so the circle
//     is told it was a false alarm; an all-clear refused as `not-alerted` (the backend is still counting
//     down and would alert) becomes a cancel.
//  5. If the backend has not acknowledged the current deadline when alerting starts, the machine keeps
//     retrying and `canFallBackToDirectCall` is true, so the screen offers "Call <first contact>" and a
//     pre-filled message the user sends themselves.
//  6. With nobody in the circle nothing is sent and nothing retried (`RemoteStatus.noCircle`); the
//     countdown still runs and the screens offer the local emergency number.
//  7. `arm` is an idempotent upsert keyed by event id: retries re-send it with the deadline that applies
//     now, and a deadline in the past means "alert now".
//  8. The server's word ends an emergency: a reply or a watched status of `cancelled` or `resolved` (another
//     device, or a lost reply) resolves it as delivered with that outcome and stops every retry; a reply a call
//     cannot give is a transient failure, never success. A reply of `failed` (the server tried and got through
//     to nobody) is final too: it moves to alerting with nothing more to send (`Refusal.alertsFailed`), so the
//     screen offers the direct call and message at once.
//  9. A result counts only for the call that is outstanding: an answer to a cancel that has since become an
//     all-clear (or the reverse), or to the arm, never touches the outbox entry.
// 10. Every call for an emergency goes out as the account it was triggered under (`EmergencyAccount`);
//     signed in as anyone else it is a transient failure and waits for that account.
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
    /// The circle is empty: nothing is sent and nothing retried.
    case noCircle
    /// The backend refused for good; nothing is retried. `Refusal.message` can be shown.
    case refused(Refusal)

    var failures: Int {
        if case .failing(let attempts, _) = self { attempts } else { 0 }
    }

    /// Nothing more will be sent: nobody to alert, or the backend said no for good.
    var isFinal: Bool {
        switch self {
        case .noCircle, .refused: true
        case .pending, .confirmed, .failing: false
        }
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

    var remote: RemoteStatus? {
        switch self {
        case .idle: nil
        case .countdown(_, _, let r), .alerting(_, _, _, let r), .resolved(_, _, _, let r): r
        }
    }

    /// The screen should offer a direct call and message: the circle is due to be alerted but the backend
    /// has not acknowledged it.
    public var canFallBackToDirectCall: Bool {
        guard case .alerting(_, _, _, let remote) = self, remote != .noCircle else { return false }
        return remote != .confirmed || automatedAlertsFailed
    }

    /// The backend tried and reached nobody: every person's best attempt is a failure. The screen says so
    /// and offers the direct call and message, whatever the backend acknowledged.
    public var automatedAlertsFailed: Bool {
        guard case .alerting(_, let attempts, _, _) = self, !attempts.isEmpty else { return false }
        return attempts.allSatisfy { if case .failed = $0.status { true } else { false } }
    }

    /// Nobody can be alerted: the circle is empty. The screens offer the emergency number instead.
    public var hasNobodyToAlert: Bool { remote == .noCircle }

    /// Where the cancel or all-clear of a resolved emergency stands; `nil` unless resolved.
    public var resolutionDelivery: ResolutionDelivery? {
        if case .resolved(_, _, _, let remote) = self { remote.resolutionDelivery } else { nil }
    }
}

/// A permanent "no" from the backend.
public struct Refusal: Codable, Sendable, Equatable {
    /// A cancel that arrived after alerting began.
    public static let alreadyAlerting = "already-alerting"
    /// An all-clear that arrived while the backend was still counting down.
    public static let notAlerted = "not-alerted"
    /// The emergency had already been cancelled or resolved, or nobody was reached so there is nobody to tell.
    public static let alreadyEnded = "already-ended"
    /// The backend never had this emergency.
    public static let notFound = "not-found"
    /// Not a server reason: the server answered that it tried and got the alert through to nobody.
    public static let alertsFailed = "alerts-failed"
    static let failedRemotely = Refusal(code: alertsFailed,
        message: "RescueMate couldn't get your alert through. Call your circle or emergency services directly.")

    /// Stable reason: "rate-limited", "too-old", "invalid", "not-found", "already-ended", "not-alerted",
    /// "already-alerting".
    public var code: String
    /// One sentence the screen can show as is.
    public var message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

/// Which backend call a result answers.
public enum RemoteCall: Sendable, Equatable {
    case arm, alertNow, cancel, resolve
}

/// Who an emergency's calls may go out as. An emergency carries one person's circle and medical details, so
/// it is sent only as their account, never as whoever is signed in by the time a retry runs.
public enum EmergencyAccount {
    /// The account the calls must go out as: the one the emergency was triggered under or, for one triggered
    /// before any account held this phone's details, the account that holds them now.
    public static func sender(owner: String?, holder: String?) -> String? { owner ?? holder }

    /// Only as that account, and never when nobody is known to own it.
    public static func maySend(as sender: String?, signedIn uid: String?) -> Bool {
        sender != nil && sender == uid
    }
}

/// A cancel or all-clear the backend has not acknowledged yet.
public struct PendingResolution: Codable, Sendable, Equatable, Identifiable {
    /// After this long an undelivered resolution is dropped: the circle has long since acted on the alert.
    public static let lifetime: TimeInterval = 24 * 60 * 60

    public var record: EmergencyRecord
    public var failures: Int

    public var id: String { record.id }

    public init(record: EmergencyRecord, failures: Int = 0) {
        self.record = record
        self.failures = failures
    }

    func hasExpired(at now: Date) -> Bool { now.timeIntervalSince(record.resolvedAt) >= Self.lifetime }

    /// `.sending` until a call has failed, then `.retrying`. Delivered and refused entries leave the outbox.
    public var delivery: ResolutionDelivery { failures == 0 ? .sending : .retrying(attempts: failures) }
}

/// What the screens may truthfully say about a cancel or an all-clear. Read it with the resolution's outcome:
/// `.delivered` for `.cancelled` means the backend stopped the countdown before anyone was alerted; for
/// `.markedSafe` it means the backend has the all-clear and is telling the circle.
public enum ResolutionDelivery: Sendable, Equatable {
    /// Nothing was ever sent for this emergency (nobody in the circle), so there was nothing to call off.
    case notNeeded
    /// Sent; no answer yet.
    case sending
    /// The backend acknowledged it.
    case delivered
    /// Not delivered yet: `attempts` calls failed (offline, timeout, server error) and it is being retried.
    case retrying(attempts: Int)
    /// The backend said no for good; nothing more is sent. `Refusal.code` says why (`Refusal.alreadyEnded`,
    /// `Refusal.notFound`…); `Refusal.message` is one sentence that can be shown as is.
    case refused(Refusal)
}

extension RemoteStatus {
    var resolutionDelivery: ResolutionDelivery {
        switch self {
        case .noCircle: .notNeeded
        case .pending: .sending
        case .confirmed: .delivered
        case .failing(let attempts, _): .retrying(attempts: attempts)
        case .refused(let refusal): .refused(refusal)
        }
    }
}

/// What the machine owns and what is persisted: the current emergency and the undelivered resolutions.
public struct EmergencySnapshot: Codable, Sendable, Equatable {
    public var current: EmergencyState
    public var outbox: [PendingResolution]

    public init(current: EmergencyState = .idle, outbox: [PendingResolution] = []) {
        self.current = current
        self.outbox = outbox
    }

    /// The emergencies that still have something to send: the active one and every undelivered resolution.
    public var unfinished: [EmergencyEvent] {
        let active: [EmergencyEvent] = switch current {
        case .countdown(let event, _, _), .alerting(let event, _, _, _): [event]
        case .idle, .resolved: []
        }
        return active + outbox.map(\.record.event)
    }
}

/// What the backend needs to alert the circle at `deadline`.
public struct ArmRequest: Codable, Sendable, Equatable {
    public var eventID: String
    public var kind: TriggerKind
    public var triggeredAt: Date
    public var deadline: Date
    public var location: Coordinate?
    /// The account to send it as (`EmergencyAccount.sender`).
    public var ownerUID: String?

    public init(event: EmergencyEvent, deadline: Date) {
        eventID = event.id
        kind = event.kind
        triggeredAt = event.triggeredAt
        self.deadline = deadline
        location = event.location
        ownerUID = event.ownerUID
    }
}

public struct EmergencyMachine: Sendable {
    public enum Input: Sendable, Equatable {
        /// `hasCircle` is false when nobody is in the circle. `owner` is the account holding this phone's details.
        case trigger(TriggerKind, id: String, at: Date, location: Coordinate?, hasCircle: Bool, owner: String? = nil)
        case userIsOK(at: Date)
        /// "I'm OK" from the deadline notification. It can only cancel that event's countdown before its
        /// deadline; it never marks an alerting person safe, however late it is handled.
        case cancelCountdown(eventID: String, at: Date)
        case alertNow(at: Date)
        case deadlineReached(at: Date)
        /// The backend accepted `arm` or `alertNowRemote` for this event.
        /// The backend accepted an arm sent with `deadline`, or (`nil`) an `alertNowRemote`.
        case armed(eventID: String, deadline: Date? = nil)
        case armFailed(eventID: String, reason: String)
        /// `alertNowRemote`, `cancelRemote` or `resolveRemote` failed and can be retried.
        case dispatchFailed(eventID: String, reason: String, call: RemoteCall)
        /// The backend refused `call` for good. Never retried.
        case refused(eventID: String, Refusal, call: RemoteCall)
        /// The backend accepted `cancelRemote` (`.cancel`) or `resolveRemote` (`.resolve`).
        case resolutionDelivered(eventID: String, call: RemoteCall)
        /// The server says this emergency has ended with `outcome`: cancelled before anyone was alerted, or
        /// resolved (`.markedSafe`), here or on another device.
        case endedRemotely(eventID: String, EmergencyOutcome, at: Date)
        /// A reply says the server is alerting and has given up: nobody could be reached.
        case failedRemotely(eventID: String, at: Date)
        /// A `retryDispatch` delay has passed.
        case retryDue(eventID: String, at: Date)
        case attemptsUpdated(eventID: String, [ContactAttempt], at: Date)
        case markSafe(at: Date)
        /// The user has read the resolved screen.
        case dismiss
        case connectivityRestored(at: Date)
        case restored(EmergencySnapshot, now: Date)

        var eventID: String? {
            switch self {
            case .armed(let id, _), .armFailed(let id, _), .dispatchFailed(let id, _, _), .refused(let id, _, _),
                 .resolutionDelivered(let id, _), .retryDue(let id, _), .attemptsUpdated(let id, _, _),
                 .cancelCountdown(let id, _), .endedRemotely(let id, _, _), .failedRemotely(let id, _): id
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
        /// Always first when the snapshot changed, so a crash after it loses nothing.
        case persist(EmergencySnapshot)
        /// Add to history, or replace the record with the same event id.
        case archive(EmergencyRecord)
        /// After `after`, send `.retryDue(eventID, at:)`.
        case retryDispatch(eventID: String, after: Duration)
        case log(String)
    }

    /// A held SOS is already a deliberate call for help: its countdown only has to catch an accidental hold.
    public static let manualSOSCountdown: TimeInterval = 10

    /// Seconds between an automatic trigger (a fall, an abnormal heart rate) and alerting: the person's
    /// setting. A manual SOS uses `manualSOSCountdown`.
    public var countdown: TimeInterval

    public init(countdown: TimeInterval = 60) {
        self.countdown = countdown
    }

    /// 2, 4, 8, 16, then 30 seconds.
    public static func retryDelay(afterFailures failures: Int) -> Duration {
        .seconds(min(1 << min(max(failures, 1), 5), 30))
    }

    public func reduce(_ snapshot: EmergencySnapshot, _ input: Input) -> (snapshot: EmergencySnapshot, effects: [Effect]) {
        var next = snapshot
        var effects = transition(&next, input)
        if next != snapshot { effects.insert(.persist(next), at: 0) }
        return (next, effects)
    }

    private func transition(_ s: inout EmergencySnapshot, _ input: Input) -> [Effect] {
        switch input {
        case .restored(let saved, let now):
            guard s == EmergencySnapshot() else { return [] }
            return restore(&s, saved, now: now)
        case .connectivityRestored(let now):
            return expire(&s, now: now) + s.outbox.map(send) + rearmIfFailing(s.current)
        default:
            break
        }
        if let id = input.eventID, let index = s.outbox.firstIndex(where: { $0.id == id }) {
            return deliver(&s, index, input)
        }
        if let id = input.eventID, id != s.current.event?.id { return [] } // a late answer about another event
        let (current, effects) = transition(s.current, input, outbox: &s.outbox)
        s.current = current
        return effects
    }

    // MARK: - The current emergency

    private func transition(_ state: EmergencyState, _ input: Input,
                            outbox: inout [PendingResolution]) -> (EmergencyState, [Effect]) {
        switch (state, input) {
        // MARK: Trigger
        case (.idle, .trigger(let kind, let id, let at, let location, let hasCircle, let owner)),
             (.resolved, .trigger(let kind, let id, let at, let location, let hasCircle, let owner)):
            guard kind != .incoming else { return (state, [.log("Ignored an incoming alert as a trigger.")]) }
            let event = EmergencyEvent(id: id, kind: kind, triggeredAt: at, location: location, ownerUID: owner)
            let deadline = at.addingTimeInterval(kind == .manualSOS ? Self.manualSOSCountdown : countdown)
            guard hasCircle else {
                return (.countdown(event, deadline: deadline, remote: .noCircle),
                        [.scheduleDeadlineNotification(at: deadline),
                         .log("Nobody is in the circle: nothing will be sent.")])
            }
            return (.countdown(event, deadline: deadline, remote: .pending),
                    [.arm(ArmRequest(event: event, deadline: deadline)),
                     .scheduleDeadlineNotification(at: deadline),
                     .startLocationTracking])
        case (_, .trigger(let kind, _, _, _, _, _)):
            return (state, [.log("Ignored a \(kind.rawValue) trigger: an emergency is already active.")])

        // MARK: Countdown
        case (.countdown(let event, let deadline, let remote), .userIsOK(let at)),
             (.countdown(let event, let deadline, let remote), .markSafe(let at)):
            return resolve(event, at < deadline ? .cancelled : .markedSafe, at: at, attempts: [], remote: remote,
                           outbox: &outbox)
        case (.countdown(let event, let deadline, let remote), .cancelCountdown(_, let at)) where at < deadline:
            return resolve(event, .cancelled, at: at, attempts: [], remote: remote, outbox: &outbox)
        case (.countdown(let event, let deadline, let remote), .alertNow(let at)):
            return startAlerting(event, deadline: deadline, remote: remote, since: min(at, deadline))
        case (.countdown(let event, let deadline, let remote), .deadlineReached(let at)):
            guard at >= deadline else { return (state, []) }
            return startAlerting(event, deadline: deadline, remote: remote, since: deadline)
        case (.countdown(let event, let deadline, let remote), .attemptsUpdated(_, let attempts, let at))
            where !attempts.isEmpty && remote != .noCircle:
            // The backend's clock reached the deadline first; it is already alerting.
            return (.alerting(event, attempts: attempts, since: min(at, deadline), remote: .confirmed),
                    [.cancelNotifications])
        case (.countdown(let event, let deadline, let remote), .armed(_, _)) where remote != .noCircle:
            return (.countdown(event, deadline: deadline, remote: .confirmed), [])
        case (.countdown(let event, let deadline, let remote), .armFailed(_, let reason)),
             (.countdown(let event, let deadline, let remote), .dispatchFailed(_, let reason, _)):
            guard !remote.isFinal else { return (state, []) }
            let failing = RemoteStatus.failing(attempts: remote.failures + 1, reason: reason)
            return (.countdown(event, deadline: deadline, remote: failing), retry(event.id, failing))
        case (.countdown(let event, let deadline, let remote), .refused(_, let refusal, _)) where remote != .noCircle:
            return (.countdown(event, deadline: deadline, remote: .refused(refusal)), [refusedLog(refusal)])
        case (.countdown(let event, let deadline, .failing), .retryDue(_, _)):
            return (state, [.arm(ArmRequest(event: event, deadline: deadline))])
        case (.countdown(let event, _, let remote), .endedRemotely(_, let outcome, let at)) where remote != .noCircle:
            return endedRemotely(event, outcome, at: at, attempts: [])
        case (.countdown(let event, let deadline, let remote), .failedRemotely(_, let at)) where remote != .noCircle:
            // The server's clock reached the deadline first, alerted, and reached nobody.
            return (.alerting(event, attempts: [], since: min(at, deadline), remote: .refused(.failedRemotely)),
                    [.cancelNotifications, refusedLog(.failedRemotely)])

        // MARK: Alerting
        case (.alerting(let event, let attempts, _, let remote), .userIsOK(let at)),
             (.alerting(let event, let attempts, _, let remote), .markSafe(let at)):
            return resolve(event, .markedSafe, at: at, attempts: attempts, remote: remote, outbox: &outbox)
        case (.alerting(let event, _, let since, let remote), .attemptsUpdated(_, let attempts, _))
            where remote != .noCircle:
            // Progress can come from a snapshot older than the server's "failed" answer: it adds the details but
            // never takes back that final word, so the direct call and message stay offered.
            let kept: RemoteStatus = remote == .refused(.failedRemotely) ? remote : .confirmed
            return (.alerting(event, attempts: attempts, since: since, remote: kept), [])
        case (.alerting(let event, let attempts, let since, let remote), .armed(_, let armedFor))
            where remote != .noCircle && remote != .refused(.failedRemotely):
            // The answer to an arm sent during the countdown says the backend holds the old, later deadline.
            // Only the arm sent for `since` (or an alert-now) confirms that it is alerting. Once the server said
            // it failed, an "armed" or "alerting" answer is an older one arriving late.
            if let armedFor, armedFor > since { return (state, []) }
            return (.alerting(event, attempts: attempts, since: since, remote: .confirmed), [])
        case (.alerting(let event, let attempts, let since, let remote), .armFailed(_, let reason)),
             (.alerting(let event, let attempts, let since, let remote), .dispatchFailed(_, let reason, _)):
            guard !remote.isFinal else { return (state, []) }
            let failing = RemoteStatus.failing(attempts: remote.failures + 1, reason: reason)
            return (.alerting(event, attempts: attempts, since: since, remote: failing), retry(event.id, failing))
        case (.alerting(let event, let attempts, let since, let remote), .refused(_, let refusal, _))
            where remote != .noCircle:
            return (.alerting(event, attempts: attempts, since: since, remote: .refused(refusal)), [refusedLog(refusal)])
        case (.alerting(let event, _, let since, .failing), .retryDue(_, _)):
            return (state, [.arm(ArmRequest(event: event, deadline: since))])
        case (.alerting(let event, let attempts, _, let remote), .endedRemotely(_, let outcome, let at))
            where remote != .noCircle:
            return endedRemotely(event, outcome, at: at, attempts: attempts)
        case (.alerting(let event, let attempts, let since, let remote), .failedRemotely)
            where remote != .noCircle:
            return (.alerting(event, attempts: attempts, since: since, remote: .refused(.failedRemotely)),
                    [refusedLog(.failedRemotely)])

        // MARK: Resolved (delivery is the outbox's job)
        case (.resolved, .dismiss):
            return (.idle, [])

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
        case .confirmed, .noCircle, .refused:
            break // The backend alerts on its own, there is nobody to alert, or it said no for good.
        case .pending, .failing:
            effects.append(.arm(ArmRequest(event: event, deadline: since)))
        }
        return (.alerting(event, attempts: [], since: since, remote: remote), effects)
    }

    /// The server ended it (another device, or a reply this phone never saw): nothing is left to send.
    private func endedRemotely(_ event: EmergencyEvent, _ outcome: EmergencyOutcome, at: Date,
                               attempts: [ContactAttempt]) -> (EmergencyState, [Effect]) {
        let record = EmergencyRecord(event: event, outcome: outcome, resolvedAt: at, attempts: attempts)
        return (.resolved(event, outcome: outcome, at: at, remote: .confirmed),
                [.cancelNotifications, .stopLocationTracking, .archive(record),
                 .log("The server ended \(event.id) as \(outcome.rawValue).")])
    }

    private func resolve(_ event: EmergencyEvent, _ outcome: EmergencyOutcome, at: Date, attempts: [ContactAttempt],
                         remote: RemoteStatus, outbox: inout [PendingResolution]) -> (EmergencyState, [Effect]) {
        let record = EmergencyRecord(event: event, outcome: outcome, resolvedAt: at, attempts: attempts)
        let ending: [Effect] = [.cancelNotifications, .stopLocationTracking, .archive(record)]
        guard remote != .noCircle else { return (.resolved(event, outcome: outcome, at: at, remote: .noCircle), ending) }
        let pending = PendingResolution(record: record)
        outbox.removeAll { $0.id == pending.id }
        outbox.append(pending)
        return (.resolved(event, outcome: outcome, at: at, remote: .pending), [send(pending)] + ending)
    }

    // MARK: - The outbox

    private func send(_ pending: PendingResolution) -> Effect {
        pending.record.outcome == .cancelled
            ? .cancelRemote(eventID: pending.id)
            : .resolveRemote(eventID: pending.id, pending.record.outcome)
    }

    /// The call an outbox entry is waiting on.
    private func call(_ pending: PendingResolution) -> RemoteCall {
        pending.record.outcome == .cancelled ? .cancel : .resolve
    }

    private func deliver(_ s: inout EmergencySnapshot, _ index: Int, _ input: Input) -> [Effect] {
        let id = s.outbox[index].id
        let outstanding = call(s.outbox[index])
        switch input {
        case .resolutionDelivered(_, let answered) where answered != outstanding,
             .dispatchFailed(_, _, let answered) where answered != outstanding,
             .refused(_, _, let answered) where answered != outstanding:
            // An answer to the arm, or to the cancel this entry has since replaced with an all-clear (or the
            // reverse): the call the entry holds is still outstanding.
            return [.log("Ignored a late answer to an earlier call for \(id).")]
        case .endedRemotely(_, let outcome, _):
            // The server has it ended, with this outcome whatever this phone last sent.
            var record = s.outbox.remove(at: index).record
            let changed = record.outcome != outcome
            record.outcome = outcome
            if case .resolved(let event, _, let at, _) = s.current, event.id == id {
                s.current = .resolved(event, outcome: outcome, at: at, remote: .confirmed)
            }
            return changed ? [.archive(record)] : []
        case .resolutionDelivered:
            s.outbox.remove(at: index)
            mirror(&s, id, .confirmed)
            return []
        case .dispatchFailed(_, let reason, _):
            s.outbox[index].failures += 1
            let failing = RemoteStatus.failing(attempts: s.outbox[index].failures, reason: reason)
            mirror(&s, id, failing)
            return retry(id, failing)
        case .retryDue(_, let now):
            guard !s.outbox[index].hasExpired(at: now) else { return expire(&s, now: now) }
            return [send(s.outbox[index])]
        case .refused(_, let refusal, _):
            let outcome = s.outbox[index].record.outcome
            let switched: EmergencyOutcome? = switch (refusal.code, outcome) {
            case (Refusal.alreadyAlerting, .cancelled): .markedSafe // The circle is being alerted: tell them.
            case (Refusal.notAlerted, .markedSafe): .cancelled // Still counting down: stop it.
            default: nil
            }
            guard let switched else {
                // Permanent: nothing more can be delivered, and the screen says so.
                s.outbox.remove(at: index)
                mirror(&s, id, .refused(refusal))
                return [refusedLog(refusal)]
            }
            s.outbox[index].record.outcome = switched
            s.outbox[index].failures = 0
            if case .resolved(let event, outcome, let at, _) = s.current, event.id == id {
                s.current = .resolved(event, outcome: switched, at: at, remote: .pending)
            }
            return [send(s.outbox[index]), .archive(s.outbox[index].record),
                    .log("The backend refused the \(outcome.rawValue) resolution (\(refusal.code)); sending \(switched.rawValue) instead.")]
        default:
            return []
        }
    }

    /// Keeps a resolved screen's status in step with its outbox entry.
    private func mirror(_ s: inout EmergencySnapshot, _ id: String, _ remote: RemoteStatus) {
        if case .resolved(let event, let outcome, let at, _) = s.current, event.id == id {
            s.current = .resolved(event, outcome: outcome, at: at, remote: remote)
        }
    }

    private func expire(_ s: inout EmergencySnapshot, now: Date) -> [Effect] {
        let expired = s.outbox.filter { $0.hasExpired(at: now) }
        guard !expired.isEmpty else { return [] }
        s.outbox.removeAll { $0.hasExpired(at: now) }
        return expired.map { .log("Gave up on the \($0.record.outcome.rawValue) resolution for \($0.id) after 24 hours.") }
    }

    private func refusedLog(_ refusal: Refusal) -> Effect {
        .log("The backend refused (\(refusal.code)): \(refusal.message)")
    }

    private func retry(_ id: String, _ failing: RemoteStatus) -> [Effect] {
        guard case .failing(let attempts, let reason) = failing else { return [] }
        return [.retryDispatch(eventID: id, after: Self.retryDelay(afterFailures: attempts)),
                .log("Backend call failed (\(attempts)): \(reason)")]
    }

    private func rearmIfFailing(_ state: EmergencyState) -> [Effect] {
        switch state {
        case .countdown(let event, let deadline, .failing): [.arm(ArmRequest(event: event, deadline: deadline))]
        case .alerting(let event, _, let since, .failing): [.arm(ArmRequest(event: event, deadline: since))]
        default: []
        }
    }

    // MARK: - Restore (launch)

    private func restore(_ s: inout EmergencySnapshot, _ saved: EmergencySnapshot, now: Date) -> [Effect] {
        s.outbox = saved.outbox
        let effects = expire(&s, now: now) + s.outbox.map(send)
        switch saved.current {
        case .idle, .resolved:
            s.current = .idle // A resolved screen is not shown again; the outbox carries its delivery.
            return effects
        case .countdown(let event, let deadline, let remote):
            guard now < deadline else {
                let (state, alerting) = startAlerting(event, deadline: deadline, remote: remote, since: deadline)
                s.current = state
                return effects + alerting + tracking(remote)
            }
            s.current = saved.current
            let rearm: [Effect] = needsArm(remote) ? [.arm(ArmRequest(event: event, deadline: deadline))] : []
            return effects + rearm + [.scheduleDeadlineNotification(at: deadline)] + tracking(remote)
        case .alerting(let event, _, let since, let remote):
            s.current = saved.current
            let rearm: [Effect] = needsArm(remote) ? [.arm(ArmRequest(event: event, deadline: since))] : []
            return effects + rearm + tracking(remote)
        }
    }

    private func needsArm(_ remote: RemoteStatus) -> Bool {
        switch remote {
        case .pending, .failing: true
        case .confirmed, .noCircle, .refused: false
        }
    }

    private func tracking(_ remote: RemoteStatus) -> [Effect] {
        remote == .noCircle ? [] : [.startLocationTracking]
    }
}

/// The last location the backend acknowledged for one emergency, in the arm request or a location update.
/// What the circle can see; the phone's latest fix may be newer.
public struct SharedLocation: Sendable, Equatable {
    public var eventID: String
    public var coordinate: Coordinate
    /// When the backend acknowledged it.
    public var acknowledgedAt: Date

    public init(eventID: String, coordinate: Coordinate, acknowledgedAt: Date) {
        self.eventID = eventID
        self.coordinate = coordinate
        self.acknowledgedAt = acknowledgedAt
    }

    /// What is shared after `ack`: acknowledgements for anything but the active emergency are ignored, and
    /// acknowledgements can arrive out of order, so an older fix never replaces a newer one.
    public static func after(_ ack: SharedLocation, current: SharedLocation?, activeEventID: String?) -> SharedLocation? {
        guard ack.eventID == activeEventID else { return current?.eventID == activeEventID ? current : nil }
        guard let current, current.eventID == ack.eventID else { return ack }
        return ack.coordinate.timestamp >= current.coordinate.timestamp ? ack : current
    }
}
