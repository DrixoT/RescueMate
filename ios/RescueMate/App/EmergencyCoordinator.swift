import Foundation
import Observation
import os
import RescueMateCore

/// What the coordinator reads from the rest of the app at the moment it acts.
struct AlertContext {
    var senderName: String
    var circle: [EmergencyContact]
    var medicalSummary: String?
    var countdownSeconds: Int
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

    @ObservationIgnored var context: () -> AlertContext = {
        AlertContext(senderName: "", circle: [], medicalSummary: nil, countdownSeconds: 60)
    }
    @ObservationIgnored var persist: (EmergencySnapshot) async -> Void = { _ in }
    @ObservationIgnored var archive: (EmergencyRecord) -> Void = { _ in }
    @ObservationIgnored var lastKnownLocation: () -> Coordinate? = { nil }

    private enum Job: Hashable { case deadline, status, location, falls, heart }

    @ObservationIgnored private let env: AppEnvironment
    @ObservationIgnored private let inbox: AsyncStream<EmergencyMachine.Input>.Continuation
    @ObservationIgnored private var jobs: [Job: Task<Void, Never>] = [:]
    /// One pending retry per event: the current emergency and each outbox entry retry independently.
    @ObservationIgnored private var retries: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var deadlineScheduled: Date?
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

    // MARK: - What the app calls

    func restore(_ snapshot: EmergencySnapshot) { send(.restored(snapshot, now: env.clock.now())) }

    /// Re-sends undelivered resolutions and a failing arm straight away.
    func connectivityRestored() { send(.connectivityRestored(at: env.clock.now())) }

    /// On return to the foreground: a countdown that ended while suspended moves on now.
    func recheckDeadline() {
        if case .countdown = state { send(.deadlineReached(at: env.clock.now())) }
    }

    /// Heart rate is always read for display; it and falls only trigger while `protection` is on.
    func monitor(protection: Bool, fallDetection: Bool) {
        if isProtected != protection { heartRateAnalyzer = HeartRateAnalyzer() }
        isProtected = protection
        if jobs[.heart] == nil {
            let samples = env.heartRate.heartRates()
            jobs[.heart] = Task { [weak self] in
                for await sample in samples { self?.ingest(sample) }
            }
        }
        if protection && fallDetection && env.motion.isAvailable {
            guard jobs[.falls] == nil else { return }
            let samples = env.motion.accelerations()
            jobs[.falls] = Task { [weak self] in
                for await sample in samples {
                    guard let self else { return }
                    if fallDetector.ingest(sample) { trigger(.fallDetected) }
                }
            }
        } else {
            cancel(.falls)
            fallDetector = FallDetector()
        }
    }

    // MARK: - Machine loop

    private func send(_ input: EmergencyMachine.Input) { inbox.yield(input) }

    private func trigger(_ kind: TriggerKind) {
        send(.trigger(kind, id: UUID().uuidString, at: env.clock.now(), location: lastKnownLocation(),
                      hasCircle: !context().circle.isEmpty))
    }

    private func ingest(_ sample: HeartRateSample) {
        heartRate = sample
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
        case .arm(let request):
            let context = context()
            call(request.eventID, ok: EmergencyMachine.Input.armed, failed: EmergencyMachine.Input.armFailed) {
                try await alerts.arm(request, senderName: context.senderName, circle: context.circle,
                                     medicalSummary: context.medicalSummary)
            }
        case .alertNowRemote(let id):
            call(id, ok: EmergencyMachine.Input.armed, failed: EmergencyMachine.Input.dispatchFailed) {
                try await alerts.alertNow(eventID: id)
            }
        case .cancelRemote(let id):
            Task { [weak self] in
                do {
                    try await alerts.cancel(eventID: id)
                    self?.send(.resolutionDelivered(eventID: id))
                } catch AlertDispatchError.alreadyAlerting {
                    self?.send(.cancelRejected(eventID: id))
                } catch {
                    self?.send(.dispatchFailed(eventID: id, reason: error.localizedDescription))
                }
            }
        case .resolveRemote(let id, let outcome):
            call(id, ok: EmergencyMachine.Input.resolutionDelivered, failed: EmergencyMachine.Input.dispatchFailed) {
                try await alerts.resolve(eventID: id, outcome: outcome)
            }
        case .scheduleDeadlineNotification(let date):
            guard let id = state.event?.id else { return }
            Task { [env, log] in
                do { try await env.notifications.scheduleDeadline(at: date, eventID: id) } catch {
                    log.error("Deadline notification not scheduled: \(error.localizedDescription, privacy: .public)")
                }
            }
        case .cancelNotifications:
            Task { [env] in await env.notifications.cancelEmergencyNotifications() }
        case .startLocationTracking:
            env.location.setEmergencyTracking(true)
            guard jobs[.location] == nil else { return }
            let updates = env.location.locations()
            jobs[.location] = Task { [weak self, alerts] in
                for await location in updates {
                    guard let id = self?.state.event?.id else { continue }
                    try? await alerts.updateLocation(eventID: id, location)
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

    /// Runs a backend call off the loop and reports its answer as an input.
    private func call(_ id: String, ok: @escaping (String) -> EmergencyMachine.Input,
                      failed: @escaping (String, String) -> EmergencyMachine.Input,
                      _ work: @escaping () async throws -> Void) {
        Task { [weak self] in
            do {
                try await work()
                self?.send(ok(id))
            } catch {
                self?.send(failed(id, error.localizedDescription))
            }
        }
    }

    /// Timers and subscriptions that follow from the state rather than from an effect.
    private func syncJobs() {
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

        switch state {
        case .countdown(let event, _, _), .alerting(let event, _, _, _):
            guard statusEventID != event.id else { break }
            statusEventID = event.id
            jobs[.status]?.cancel()
            let updates = env.alerts.status(eventID: event.id)
            jobs[.status] = Task { [weak self, clock = env.clock] in
                for await attempts in updates {
                    self?.send(.attemptsUpdated(eventID: event.id, attempts, at: clock.now()))
                }
            }
        case .idle, .resolved:
            statusEventID = nil
            cancel(.status)
        }

        if state.isIdle { cancel(.location) }
    }

    private func cancel(_ job: Job) {
        jobs[job]?.cancel()
        jobs[job] = nil
    }
}
