import Foundation
import RescueMateCore

// Deterministic stand-ins that make the app look and behave as if everything were connected.
// Never used by `.live()`; reachable in Release only with `-demo`.

extension AppEnvironment {
    /// `attention` turns off what Guard's readiness list reports (location, notifications) and unpairs the sensor.
    static func preview(signedIn: Bool = true, attention: Bool = false,
                        allClearPartiallyFails: Bool = false) -> AppEnvironment {
        let denied: Set<Permission> = attention ? [.location, .notifications] : []
        return AppEnvironment(
            store: LocalStore(directory: .temporaryDirectory.appending(path: "preview-\(UUID().uuidString)")),
            initialSnapshot: PreviewPersona.snapshot,
            auth: PreviewAuth(signedIn: signedIn),
            cloud: PreviewCloudSync(),
            alerts: PreviewAlertDispatcher(allClearPartiallyFails: allClearPartiallyFails),
            push: PreviewPush(),
            location: PreviewLocation(granted: attention ? .denied : .always),
            motion: PreviewMotion(),
            heartRate: PreviewHeartRate(isConnected: !attention),
            notifications: PreviewNotifications(granted: attention ? .denied : .allowed),
            assistant: PreviewVoiceAssistant(),
            contactsImporter: PreviewContactsImporter(),
            permissions: PreviewPermissions(denied: denied),
            connectivity: PreviewConnectivity(),
            clock: .live
        )
    }
}

/// A stream that yields `value(n)` every `interval` until cancelled.
private func ticking<T: Sendable>(every interval: Duration, _ value: @escaping (Int) -> T) -> AsyncStream<T> {
    AsyncStream { continuation in
        let task = Task {
            var n = 0
            while !Task.isCancelled {
                continuation.yield(value(n))
                n += 1
                try? await Task.sleep(for: interval)
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
    }
}

final class PreviewAuth: AuthService {
    private let state: Broadcast<AuthState>

    init(signedIn: Bool) {
        state = Broadcast(signedIn ? .signedIn(PreviewPersona.authUser) : .signedOut)
    }

    func states() -> AsyncStream<AuthState> { state.stream() }
    func signInWithApple() async throws { state.send(.signedIn(PreviewPersona.authUser)) }
    func signInWithGoogle() async throws { state.send(.signedIn(PreviewPersona.authUser)) }
    func signIn(email: String, password: String) async throws { state.send(.signedIn(PreviewPersona.authUser)) }
    func signUp(email: String, password: String) async throws { state.send(.signedIn(PreviewPersona.authUser)) }
    func sendPasswordReset(email: String) async throws {}
    func signOut() async throws { state.send(.signedOut) }
    func deleteAccount() async throws { state.send(.signedOut) }
    func clearCloudCache() async throws {}
}

/// Registers nothing; incoming alerts in the demo come from `-screen incoming`.
struct PreviewPush: CloudPush {
    func register() {}
    func apnsRegistrationFailed() {}
    func registration() -> AsyncStream<PushRegistration> { AsyncStream { $0.yield(.registered) } }
    func unregister() async throws {}
    func incomingAlert(ownerUID: String, emergencyID: String) async -> IncomingAlert? { nil }
    func incomingMedical(ownerUID: String, emergencyID: String) async -> IncomingMedical? { nil }
    func incomingUpdates(ownerUID: String, emergencyID: String) -> AsyncStream<IncomingWatchEvent> {
        AsyncStream { $0.finish() }
    }
}

struct PreviewCloudSync: CloudSync {
    func download(for uid: String) async throws -> CloudRecord {
        CloudRecord(user: PreviewPersona.user, medical: PreviewPersona.medical, contacts: PreviewPersona.contacts)
    }
    func upload(_ record: CloudRecord, for uid: String) async throws {}
}

/// Walks the circle the way the backend will: at the deadline everyone is queued, the first contact is
/// called and answers, and the rest are texted.
final class PreviewAlertDispatcher: AlertDispatcher {
    private let allClearPartiallyFails: Bool
    private var circles: [String: [EmergencyContact]] = [:]
    private var runs: [String: Task<Void, Never>] = [:]
    private var statuses: [String: Broadcast<EmergencyProgress.Update>] = [:]

    init(allClearPartiallyFails: Bool) {
        self.allClearPartiallyFails = allClearPartiallyFails
    }

    func arm(_ request: ArmRequest, senderName: String, circle: [EmergencyContact],
             medical: MedicalProfile?) async throws -> EmergencyReply {
        circles[request.eventID] = circle
        start(request.eventID, at: request.deadline)
        return reply(request.eventID, request.deadline <= .now ? "alerting" : "armed")
    }

    func cancel(eventID: String, owner: String?) async throws -> EmergencyReply {
        runs[eventID]?.cancel()
        return reply(eventID, "cancelled")
    }

    func alertNow(eventID: String, owner: String?) async throws -> EmergencyReply {
        start(eventID, at: .now)
        return reply(eventID, "alerting")
    }

    func updateLocation(eventID: String, owner: String?, _ location: Coordinate) async throws {}

    func resolve(eventID: String, owner: String?, outcome: EmergencyOutcome) async throws -> EmergencyReply {
        runs[eventID]?.cancel()
        return reply(eventID, outcome == .cancelled ? "cancelled" : "resolved")
    }

    func status(eventID: String, owner: String?, circle: [EmergencyContact]) -> AsyncStream<EmergencyProgress.Update> {
        broadcast(eventID).stream()
    }

    private func reply(_ eventID: String, _ status: String) -> EmergencyReply {
        EmergencyReply(id: eventID.lowercased(), status: status)
    }

    func allClear(eventID: String, owner: String?, circle: [EmergencyContact]) -> AsyncStream<AllClearProgress> {
        let contacts = circles[eventID] ?? circle
        let failedID = allClearPartiallyFails ? contacts.last?.id : nil
        return AsyncStream { continuation in
            continuation.yield(AllClearProgress(receipts: contacts.map {
                AllClearReceipt(contactID: $0.id, state: .sending, contact: $0)
            }))
            let task = Task {
                try? await Task.sleep(for: .milliseconds(750))
                guard !Task.isCancelled else { return }
                let receipts = contacts.map { contact in
                    let state: AllClearReceipt.State = contact.id == failedID
                        ? .failed(reason: "The carrier couldn't send the text.") : .sent
                    return AllClearReceipt(contactID: contact.id, state: state, contact: contact)
                }
                continuation.yield(AllClearProgress(receipts: receipts))
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func broadcast(_ eventID: String) -> Broadcast<EmergencyProgress.Update> {
        if let existing = statuses[eventID] { return existing }
        let created = Broadcast<EmergencyProgress.Update>(replaysLatest: true)
        statuses[eventID] = created
        return created
    }

    private func start(_ eventID: String, at deadline: Date) {
        runs[eventID]?.cancel()
        let circle = circles[eventID] ?? []
        let status = broadcast(eventID)
        runs[eventID] = Task {
            guard await publish(status, circle, after: max(0, deadline.timeIntervalSinceNow), { _ in .queued }),
                  await publish(status, circle, after: 1.5, { $0 == 0 ? .calling : .queued }),
                  await publish(status, circle, after: 3, { $0 == 0 ? .reached : .queued }) else { return }
            for texted in circle.indices.dropFirst() {
                let step: (Int) -> ContactAttempt.Status = { $0 == 0 ? .reached : ($0 <= texted ? .texted : .queued) }
                guard await publish(status, circle, after: 0.8, step) else { return }
            }
        }
    }

    /// Waits, then sends everyone's status. `false` when the run was cancelled meanwhile.
    private func publish(_ status: Broadcast<EmergencyProgress.Update>, _ circle: [EmergencyContact],
                         after seconds: Double, _ statusFor: (Int) -> ContactAttempt.Status) async -> Bool {
        try? await Task.sleep(for: .seconds(seconds))
        guard !Task.isCancelled else { return false }
        status.send(.attempts(circle.indices.map {
            ContactAttempt(contactID: circle[$0].id, status: statusFor($0), updatedAt: .now)
        }))
        return true
    }
}

struct PreviewLocation: LocationService {
    var granted: LocationAccess
    private var isOn: Bool { granted == .always || granted == .whileUsing }

    func access() -> AsyncStream<LocationAccess> { AsyncStream { $0.yield(granted) } }
    func requestAccess(always: Bool) async -> LocationAccess { granted }
    func currentLocation() async throws -> Coordinate {
        guard isOn else {
            throw ServiceUnavailable(message: "Location is turned off for RescueMate.")
        }
        return PreviewPersona.location()
    }
    func locations() -> AsyncStream<Coordinate> {
        guard isOn else { return AsyncStream { $0.finish() } }
        return ticking(every: .seconds(5)) { _ in PreviewPersona.location() }
    }
    func isPrecise() -> AsyncStream<Bool> { AsyncStream { $0.yield(true) } }
    func setEmergencyTracking(_ isOn: Bool) {}
}

/// Available and quiet: a phone at rest never produces a sample worth acting on.
struct PreviewMotion: MotionService {
    var isAvailable: Bool { true }
    func accelerations() -> AsyncStream<AccelerationSample> { AsyncStream { _ in } }
    func failures() -> AsyncStream<Void> { AsyncStream { _ in } }
}

/// A chest strap reading around 72 bpm, once a second.
struct PreviewHeartRate: HeartRateService {
    var isConnected: Bool
    static let sensor = HeartRateSensor(id: "preview-strap", name: "Polar H10")
    private static let variation = [0, 1, 2, 1, 0, -1, -2, -1, 1, 0]

    func scan() -> AsyncStream<[HeartRateSensor]> { AsyncStream { $0.yield([Self.sensor]) } }
    func connect(_ sensor: HeartRateSensor) async throws {}
    func forget() async {}
    func connection() -> AsyncStream<SensorConnection> {
        AsyncStream { $0.yield(isConnected ? .connected(Self.sensor) : .none) }
    }
    func radio() -> AsyncStream<BluetoothRadio> { AsyncStream { $0.yield(.ready) } }
    func heartRates() -> AsyncStream<HeartRateSample?> {
        guard isConnected else { return AsyncStream { $0.finish() } }
        return ticking(every: .seconds(1)) { n in
            HeartRateSample(bpm: 72 + Self.variation[n % Self.variation.count], at: .now)
        }
    }
}

struct PreviewNotifications: NotificationService {
    var granted: NotificationAccess

    func access() async -> NotificationAccess { granted }
    func requestAccess() async -> NotificationAccess { granted }
    func scheduleDeadline(at date: Date, eventID: String) async throws {}
    func show(_ notice: EmergencyNotice, eventID: String) async {}
    func cancelEmergencyNotifications(eventID: String) async {}
    func pushTokens() -> AsyncStream<String> { AsyncStream { $0.finish() } }
}

/// Plays one scripted exchange, then answers anything typed.
final class PreviewVoiceAssistant: VoiceAssistant {
    private let state = Broadcast<VoiceState>(.idle)
    private let lines = Broadcast<TranscriptLine>(replaysLatest: false)
    private let level = Broadcast<Double>(0)
    private var script: Task<Void, Never>?
    private var nextID = 0

    private static let exchange: [(TranscriptLine.Speaker, String)] = [
        (.assistant, "I'm here with you. Are you hurt?"),
        (.person, "I slipped on the stairs. My ankle hurts."),
        (.assistant, "Try not to put weight on it. If you need Maya, hold SOS on the Guard tab. I'll stay with you."),
        (.person, "Okay. I'll sit down for a minute."),
        (.assistant, "Good. Keep the ankle raised if you can. I'm right here."),
    ]

    func start() async throws {
        script?.cancel()
        state.send(.connecting)
        script = Task {
            try? await Task.sleep(for: .seconds(0.6))
            for (speaker, text) in Self.exchange {
                guard !Task.isCancelled else { return }
                await say(speaker, text)
            }
            state.send(.listening)
        }
    }

    func stop() async {
        script?.cancel()
        level.send(0)
        state.send(.idle)
    }

    func send(text: String) async throws {
        append(.person, text)
        await say(.assistant, "Got it. I'm staying with you.")
        state.send(.listening)
    }

    func states() -> AsyncStream<VoiceState> { state.stream() }
    func audioLevels() -> AsyncStream<Double> { level.stream() }
    func transcript() -> AsyncStream<TranscriptLine> { lines.stream() }
    func modes() -> AsyncStream<AssistantMode> { AsyncStream { $0.yield(.online) } }

    private func say(_ speaker: TranscriptLine.Speaker, _ text: String) async {
        state.send(speaker == .assistant ? .speaking : .listening)
        append(speaker, text)
        // About 14 characters a second, with the level following a soft syllable rhythm.
        let frames = max(20, text.count * 3)
        for frame in 0..<frames {
            guard !Task.isCancelled else { return }
            level.send(0.35 + 0.3 * abs(sin(Double(frame) * 0.9)))
            try? await Task.sleep(for: .milliseconds(25))
        }
        level.send(0)
        try? await Task.sleep(for: .seconds(0.5))
    }

    private func append(_ speaker: TranscriptLine.Speaker, _ text: String) {
        nextID += 1
        lines.send(TranscriptLine(id: nextID, speaker: speaker, text: text))
    }
}

struct PreviewContactsImporter: ContactsImporter {
    func pick() async throws -> PickedContact? {
        PickedContact(name: "Riley Chen", phoneNumbers: ["+1 (415) 555-0104"])
    }
}

struct PreviewPermissions: PermissionsService {
    var denied: Set<Permission>

    func status(of permission: Permission) async -> PermissionStatus {
        denied.contains(permission) ? .denied : .granted
    }
    func request(_ permission: Permission) async -> PermissionStatus { await status(of: permission) }
}

struct PreviewConnectivity: Connectivity {
    func isOnline() -> AsyncStream<Bool> { AsyncStream { $0.yield(true) } }
}
