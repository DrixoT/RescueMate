import Foundation
import Observation
import os
import RescueMateCore

/// What the coordinator reads from the rest of the app at the moment it acts.
struct AlertContext {
    var senderName: String
    var circle: [EmergencyContact]
    /// `nil` when the person does not share their medical details.
    var medical: MedicalProfile?
    var countdownSeconds: Int
    /// The account these details are bound to; `nil` before any account has signed in on them.
    var account: String? = nil
}

/// Runs `EmergencyMachine` against the real world: one input at a time, persisting before the screen
/// changes, executing effects through the services and feeding their answers back in. Also turns fall and
/// heart-rate readings into triggers while protection is on.
@Observable
final class EmergencyCoordinator {
    /// The current emergency. Undelivered cancels and all-clears are in `outbox`.
    var state: EmergencyState { snapshot.current }
    var outbox: [PendingResolution] { snapshot.outbox }
    private var snapshot = EmergencySnapshot()
    /// The latest sensor reading, shown whether or not protection is on.
    private(set) var heartRate: HeartRateSample?
    /// A reading came and then the signal was lost (a silent strap, lost skin contact, a dropped link): heart
    /// rate is not being watched until the next reading.
    private(set) var isHeartRateLost = false
    /// Fall detection should be running but the motion sensor stopped delivering; cleared by its next sample.
    private(set) var isMotionFailing = false
    /// The current countdown's notification could not be scheduled: away from the app, nothing announces the
    /// alert. Retried when the app returns to the foreground.
    var isDeadlineNotificationMissing: Bool {
        if case .countdown(let event, _, _) = state { event.id == unscheduledDeadline } else { false }
    }
    /// The emergency whose deadline notification failed to schedule.
    private var unscheduledDeadline: String?
    /// The last location the backend acknowledged for the active emergency, and when. `nil` until one is
    /// acknowledged and once the emergency ends; a failed update leaves it as it was.
    private(set) var lastSharedLocation: SharedLocation?
    private(set) var allClearReceipts: [AllClearReceipt] = []
    private(set) var allClearAwaitsRecipients = false
    /// The all-clear was accepted and there was nobody to text: no alert had reached anyone.
    private(set) var allClearHadNobodyToTell = false

    @ObservationIgnored var context: () -> AlertContext = {
        AlertContext(senderName: "", circle: [], medical: nil, countdownSeconds: 60)
    }
    @ObservationIgnored var persist: (EmergencySnapshot) async -> Void = { _ in }
    @ObservationIgnored var archive: (EmergencyRecord) -> Void = { _ in }
    @ObservationIgnored var lastKnownLocation: () -> Coordinate? = { nil }

    private enum Job: Hashable { case deadline, status, allClear, location, falls, motionFailures, heart }

    @ObservationIgnored private let env: AppEnvironment
    @ObservationIgnored private let inbox: AsyncStream<EmergencyMachine.Input>.Continuation
    @ObservationIgnored private var jobs: [Job: Task<Void, Never>] = [:]
    /// One pending retry per event: the current emergency and each outbox entry retry independently.
    @ObservationIgnored private var retries: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var deadlineScheduled: Date?
    /// The notice last shown on the emergency notification, and for which emergency.
    @ObservationIgnored private var noticeEventID: String?
    @ObservationIgnored private var shownNotice: EmergencyNotice?
    @ObservationIgnored private var statusEventID: String?
    @ObservationIgnored private var isProtected = false
    @ObservationIgnored private var fallDetector = FallDetector()
    @ObservationIgnored private var heartRateAnalyzer = HeartRateAnalyzer()
    @ObservationIgnored private let log = Logger(subsystem: "com.drixot.rescuemate.ios", category: "emergency")

    init(env: AppEnvironment) {
        self.env = env
        let (stream, continuation) = AsyncStream.makeStream(of: EmergencyMachine.Input.self)
        inbox = continuation
        Task { [weak self] in
            for await input in stream { await self?.handle(input) }
        }
    }

    // MARK: - What screens call

    func triggerSOS() { trigger(.manualSOS) }
    func imOK() { send(.userIsOK(at: env.clock.now())) }
    func alertNow() { send(.alertNow(at: env.clock.now())) }
    func markSafe() { send(.markSafe(at: env.clock.now())) }
    func dismiss() { send(.dismiss) }

    /// "I'm OK" from a notification cancels only that emergency's countdown, and only before its deadline.
    /// Once alerting has begun no notification marks the person safe; that is the alerting screen's slide.
    func imOK(eventID: String) {
        let now = env.clock.now()
        guard case .countdown(let event, let deadline, _) = state, event.id == eventID, now < deadline else {
            recheckDeadline() // Too late: move to alerting so the notification says so.
            return log.notice("Ignored a notification action for an emergency that is not counting down.")
        }
        // The check above only decides what to log: inputs are queued, so the machine decides again when it
        // handles this one, and by then alerting may have begun.
        send(.cancelCountdown(eventID: eventID, at: now))
    }

    // MARK: - What the app calls

    func restore(_ snapshot: EmergencySnapshot) { send(.restored(snapshot, now: env.clock.now())) }

    /// Re-sends undelivered resolutions and a failing arm straight away.
    func connectivityRestored() { send(.connectivityRestored(at: env.clock.now())) }

    /// On return to the foreground: a countdown that ended while suspended moves on now, and one whose
    /// notification could not be scheduled tries again.
    func recheckDeadline() {
        guard case .countdown(let event, let deadline, _) = state else { return }
        if unscheduledDeadline == event.id, deadline > env.clock.now() {
            scheduleDeadlineNotification(at: deadline, eventID: event.id)
        }
        send(.deadlineReached(at: env.clock.now()))
    }

    /// Heart rate is always read for display; it and falls only trigger while `protection` is on.
    func monitor(protection: Bool, fallDetection: Bool) {
        if isProtected != protection { heartRateAnalyzer = HeartRateAnalyzer() }
        isProtected = protection
        if jobs[.heart] == nil {
            let samples = env.heartRate.heartRates()
            jobs[.heart] = Task { [weak self] in
                for await sample in samples {
                    if let sample { self?.ingest(sample) } else { self?.signalLost() }
                }
            }
        }
        if protection && fallDetection && env.motion.isAvailable {
            guard jobs[.falls] == nil else { return }
            // Before the samples, so a failure on starting is not missed.
            let failures = env.motion.failures()
            let samples = env.motion.accelerations()
            jobs[.motionFailures] = Task { [weak self] in
                for await _ in failures { self?.isMotionFailing = true }
            }
            jobs[.falls] = Task { [weak self] in
                for await sample in samples {
                    guard let self else { return }
                    if isMotionFailing { isMotionFailing = false }
                    if fallDetector.ingest(sample) { trigger(.fallDetected) }
                }
            }
        } else {
            cancel(.falls)
            cancel(.motionFailures)
            isMotionFailing = false
            fallDetector = FallDetector()
        }
    }

    // MARK: - Machine loop

    private func send(_ input: EmergencyMachine.Input) { inbox.yield(input) }

    private func trigger(_ kind: TriggerKind) {
        let context = context()
        send(.trigger(kind, id: UUID().uuidString, at: env.clock.now(), location: lastKnownLocation(),
                      hasCircle: !context.circle.isEmpty, owner: context.account))
    }

    /// The sensor dropped or lost skin contact: no number on screen is current, and the analyzer starts over
    /// rather than judging across the gap.
    private func signalLost() {
        if heartRate != nil { isHeartRateLost = true }
        heartRate = nil
        heartRateAnalyzer = HeartRateAnalyzer()
    }

    private func ingest(_ sample: HeartRateSample) {
        heartRate = sample
        if isHeartRateLost { isHeartRateLost = false }
        guard isProtected else { return }
        if heartRateAnalyzer.ingest(sample).isAlert { trigger(.abnormalHeartRate) }
    }

    private func handle(_ input: EmergencyMachine.Input) async {
        let machine = EmergencyMachine(countdown: TimeInterval(context().countdownSeconds))
        let (next, effects) = machine.reduce(snapshot, input)
        if case .persist(let saved) = effects.first { await persist(saved) }
        snapshot = next
        for effect in effects { run(effect) }
        syncJobs()
    }

    private func run(_ effect: EmergencyMachine.Effect) {
        let alerts = env.alerts
        switch effect {
        case .arm(var request):
            let context = context()
            // A retry minutes later must not tell the circle the person is where they were at the trigger.
            if let location = request.location, !location.isFresh(at: env.clock.now()) { request.location = nil }
            request.ownerUID = EmergencyAccount.sender(owner: request.ownerUID, holder: context.account)
            call(request.eventID, .arm, armedFor: request.deadline) { [weak self] in
                let reply = try await alerts.arm(request, senderName: context.senderName, circle: context.circle,
                                                 medical: context.medical)
                if let location = request.location { self?.shared(location, eventID: request.eventID) }
                return reply
            }
        case .alertNowRemote(let id):
            let owner = sender(of: id)
            call(id, .alertNow) { try await alerts.alertNow(eventID: id, owner: owner) }
        case .cancelRemote(let id):
            let owner = sender(of: id)
            call(id, .cancel) { try await alerts.cancel(eventID: id, owner: owner) }
        case .resolveRemote(let id, let outcome):
            let owner = sender(of: id)
            call(id, outcome == .cancelled ? .cancel : .resolve) {
                try await alerts.resolve(eventID: id, owner: owner, outcome: outcome)
            }
        case .scheduleDeadlineNotification(let date):
            guard let id = state.event?.id else { return }
            scheduleDeadlineNotification(at: date, eventID: id)
        case .cancelNotifications:
            // On resolve the notification goes. Once alerting it stays as scheduled (the countdown ended) until
            // there is something true to say (`syncJobs`).
            guard let event = state.event else { return }
            if case .alerting = state { return }
            Task { [env] in await env.notifications.cancelEmergencyNotifications(eventID: event.id) }
        case .startLocationTracking:
            env.location.setEmergencyTracking(true)
            guard jobs[.location] == nil else { return }
            let updates = env.location.locations()
            jobs[.location] = Task { [weak self, alerts] in
                for await location in updates {
                    guard let id = self?.state.event?.id else { continue }
                    let owner = self?.sender(of: id)
                    do {
                        try await alerts.updateLocation(eventID: id, owner: owner, location)
                        self?.shared(location, eventID: id)
                    } catch {}
                }
            }
        case .stopLocationTracking:
            env.location.setEmergencyTracking(false)
            cancel(.location)
        case .persist:
            break // Done in `handle`, before the state changes.
        case .archive(let record):
            archive(record)
        case .retryDispatch(let id, let delay):
            retries[id]?.cancel()
            retries[id] = Task { [weak self, clock = env.clock] in
                try? await clock.sleep(delay)
                guard !Task.isCancelled else { return }
                self?.retries[id] = nil
                self?.send(.retryDue(eventID: id, at: clock.now()))
            }
        case .log(let message):
            log.notice("\(message, privacy: .public)")
        }
    }

    /// A failure is shown on the countdown (`isDeadlineNotificationMissing`) rather than only logged.
    private func scheduleDeadlineNotification(at date: Date, eventID id: String) {
        Task { [weak self, env, log] in
            do {
                try await env.notifications.scheduleDeadline(at: date, eventID: id)
                if self?.unscheduledDeadline == id { self?.unscheduledDeadline = nil }
            } catch {
                log.error("Deadline notification not scheduled: \(error.localizedDescription, privacy: .public)")
                self?.unscheduledDeadline = id
            }
        }
    }

    /// Runs a backend call off the loop and reports its answer as an input naming the call: the reply is
    /// checked against what that call can return (`Input.reply`), a refusal is permanent, anything else is a
    /// transient failure the machine retries.
    private func call(_ id: String, _ remote: RemoteCall, armedFor deadline: Date? = nil,
                      _ work: @escaping () async throws -> EmergencyReply) {
        Task { [weak self, clock = env.clock] in
            do {
                let reply = try await work()
                self?.send(.reply(reply, to: remote, eventID: id, armedFor: deadline, at: clock.now()))
            } catch AlertDispatchError.refused(let code, let message) {
                self?.send(.refused(eventID: id, Refusal(code: code, message: message), call: remote))
            } catch {
                let reason = error.localizedDescription
                self?.send(remote == .arm ? .armFailed(eventID: id, reason: reason)
                                          : .dispatchFailed(eventID: id, reason: reason, call: remote))
            }
        }
    }

    /// The account an emergency's calls go out as (`EmergencyAccount.sender`), for the current emergency or
    /// an outbox entry.
    private func sender(of id: String) -> String? {
        let event = snapshot.outbox.first { $0.id == id }?.record.event
            ?? snapshot.current.event.flatMap { $0.id == id ? $0 : nil }
        return EmergencyAccount.sender(owner: event?.ownerUID, holder: context().account)
    }

    private func shared(_ location: Coordinate, eventID: String) {
        let ack = SharedLocation(eventID: eventID, coordinate: location, acknowledgedAt: env.clock.now())
        lastSharedLocation = SharedLocation.after(ack, current: lastSharedLocation, activeEventID: activeEventID)
    }

    private var activeEventID: String? {
        switch state {
        case .countdown(let event, _, _), .alerting(let event, _, _, _): event.id
        case .idle, .resolved: nil
        }
    }

    /// Timers and subscriptions that follow from the state rather than from an effect.
    private func syncJobs() {
        if lastSharedLocation?.eventID != activeEventID { lastSharedLocation = nil }
        // The notification says what is now true, and changes only when that does (`EmergencyState.notice`).
        if let event = state.event, let notice = state.notice,
           noticeEventID != event.id || shownNotice != notice {
            noticeEventID = event.id
            shownNotice = notice
            Task { [env] in await env.notifications.show(notice, eventID: event.id) }
        }
        if case .countdown(_, let deadline, _) = state {
            if deadlineScheduled != deadline {
                deadlineScheduled = deadline
                jobs[.deadline]?.cancel()
                jobs[.deadline] = Task { [weak self, clock = env.clock] in
                    while clock.now() < deadline {
                        try? await clock.sleep(.seconds(deadline.timeIntervalSince(clock.now())))
                        if Task.isCancelled { return }
                    }
                    self?.send(.deadlineReached(at: clock.now()))
                }
            }
        } else {
            deadlineScheduled = nil
            cancel(.deadline)
        }

        syncAllClear()
        switch state {
        case .countdown(let event, _, _), .alerting(let event, _, _, _):
            guard statusEventID != event.id else { break }
            statusEventID = event.id
            jobs[.status]?.cancel()
            let updates = env.alerts.status(eventID: event.id, owner: sender(of: event.id), circle: context().circle)
            jobs[.status] = Task { [weak self, clock = env.clock] in
                for await update in updates {
                    guard let self, !Task.isCancelled else { return }
                    switch update {
                    case .attempts(let attempts):
                        if activeEventID == event.id {
                            send(.attemptsUpdated(eventID: event.id, attempts, at: clock.now()))
                        }
                    case .ended(let outcome):
                        // Also while this phone's all-clear is waiting: the machine matches it by id.
                        send(.endedRemotely(eventID: event.id, outcome, at: clock.now()))
                    }
                }
            }
        case .resolved(_, .markedSafe, _, .pending), .resolved(_, .markedSafe, _, .failing):
            // Keep the watch available for the all-clear stream to take over once accepted.
            break
        case .idle, .resolved:
            statusEventID = nil
            cancel(.status)
        }

        if state.isIdle { cancel(.location) }
    }

    private func syncAllClear() {
        guard case .resolved(let event, .markedSafe, _, _) = state, state.resolutionDelivery == .delivered else {
            cancel(.allClear)
            if !allClearReceipts.isEmpty { allClearReceipts = [] }
            if allClearAwaitsRecipients { allClearAwaitsRecipients = false }
            if allClearHadNobodyToTell { allClearHadNobodyToTell = false }
            return
        }
        guard jobs[.allClear] == nil else { return }
        let updates = env.alerts.allClear(eventID: event.id, owner: sender(of: event.id), circle: context().circle)
        jobs[.allClear] = Task { [weak self] in
            for await progress in updates {
                guard let self, !Task.isCancelled else { return }
                if progress.receipts != allClearReceipts { allClearReceipts = progress.receipts }
                if progress.awaitsRecipients != allClearAwaitsRecipients {
                    allClearAwaitsRecipients = progress.awaitsRecipients
                }
                if progress.hadNobodyToTell != allClearHadNobodyToTell {
                    allClearHadNobodyToTell = progress.hadNobodyToTell
                }
            }
        }
    }

    private func cancel(_ job: Job) {
        jobs[job]?.cancel()
        jobs[job] = nil
    }
}
