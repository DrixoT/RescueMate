import Foundation
import Network
import RescueMateCore

// What the live build uses until each real service lands: every call says plainly that it is not there.

private func unavailable(_ message: String) -> ServiceUnavailable { ServiceUnavailable(message: message) }

private func finished<T>() -> AsyncStream<T> { AsyncStream { $0.finish() } }

private func just<T: Sendable>(_ value: T) -> AsyncStream<T> {
    AsyncStream { continuation in
        continuation.yield(value)
        continuation.finish()
    }
}

/// The build has no Firebase configuration (`GoogleService-Info.plist`), so nothing that needs an account works.
struct UnavailableAuth: AuthService {
    private var error: ServiceUnavailable {
        unavailable("Signing in isn't set up in this build, so RescueMate can't reach your account.")
    }
    func states() -> AsyncStream<AuthState> { just(.signedOut) }
    func signInWithApple() async throws { throw error }
    func signInWithGoogle() async throws { throw error }
    func signIn(email: String, password: String) async throws { throw error }
    func signUp(email: String, password: String) async throws { throw error }
    func sendPasswordReset(email: String) async throws { throw error }
    func signOut() async throws {}
    func deleteAccount() async throws { throw error }
    func clearCloudCache() async throws {}
}

struct UnavailableCloudSync: CloudSync {
    private var error: ServiceUnavailable { unavailable("Backing up to your account isn't set up in this build.") }
    func download(for uid: String) async throws -> CloudRecord { throw error }
    func upload(_ record: CloudRecord, for uid: String) async throws { throw error }
}

struct UnavailableAlertDispatcher: AlertDispatcher {
    private var error: ServiceUnavailable {
        unavailable("Alerts can't reach your circle from this build. Call them directly.")
    }
    func arm(_ request: ArmRequest, senderName: String, circle: [EmergencyContact],
             medical: MedicalProfile?) async throws -> EmergencyReply {
        throw error
    }
    func cancel(eventID: String, owner: String?) async throws -> EmergencyReply { throw error }
    func alertNow(eventID: String, owner: String?) async throws -> EmergencyReply { throw error }
    func updateLocation(eventID: String, owner: String?, _ location: Coordinate) async throws { throw error }
    func resolve(eventID: String, owner: String?, outcome: EmergencyOutcome) async throws -> EmergencyReply {
        throw error
    }
    func status(eventID: String, owner: String?, circle: [EmergencyContact]) -> AsyncStream<EmergencyProgress.Update> {
        finished()
    }
}

extension AlertDispatcher {
    /// The unavailable dispatcher and offline test doubles have no receipt progress to report.
    func allClear(eventID: String, owner: String?, circle: [EmergencyContact]) -> AsyncStream<AllClearProgress> {
        finished()
    }
}

struct UnavailablePush: CloudPush {
    func register() {}
    func apnsRegistrationFailed() {}
    func registration() -> AsyncStream<PushRegistration> { just(.idle) }
    func unregister() async throws {}
    func incomingAlert(ownerUID: String, emergencyID: String) async -> IncomingAlert? { nil }
    func incomingMedical(ownerUID: String, emergencyID: String) async -> IncomingMedical? { nil }
    func incomingUpdates(ownerUID: String, emergencyID: String) -> AsyncStream<IncomingWatchEvent> {
        just(.lost)
    }
}

struct UnavailableLocation: LocationService {
    func access() -> AsyncStream<LocationAccess> { just(.notDetermined) }
    func requestAccess(always: Bool) async -> LocationAccess { .notDetermined }
    func currentLocation() async throws -> Coordinate { throw unavailable("Location isn't available yet.") }
    func locations() -> AsyncStream<Coordinate> { finished() }
    func isPrecise() -> AsyncStream<Bool> { just(true) }
    func setEmergencyTracking(_ isOn: Bool) {}
}

struct UnavailableMotion: MotionService {
    var isAvailable: Bool { false }
    func accelerations() -> AsyncStream<AccelerationSample> { finished() }
    func failures() -> AsyncStream<Void> { finished() }
}

struct UnavailableHeartRate: HeartRateService {
    func scan() -> AsyncStream<[HeartRateSensor]> { just([]) }
    func connect(_ sensor: HeartRateSensor) async throws {
        throw unavailable("Heart-rate sensors can't be connected in this version yet.")
    }
    func forget() async {}
    func connection() -> AsyncStream<SensorConnection> { just(.none) }
    func radio() -> AsyncStream<BluetoothRadio> { just(.ready) }
    func heartRates() -> AsyncStream<HeartRateSample?> { finished() }
}

struct UnavailableNotifications: NotificationService {
    func access() async -> NotificationAccess { .notDetermined }
    func requestAccess() async -> NotificationAccess { .notDetermined }
    func scheduleDeadline(at date: Date, eventID: String) async throws {
        throw unavailable("Notifications aren't available yet.")
    }
    func show(_ notice: EmergencyNotice, eventID: String) async {}
    func cancelEmergencyNotifications(eventID: String) async {}
    func pushTokens() -> AsyncStream<String> { finished() }
}

struct UnavailableVoiceAssistant: VoiceAssistant {
    func start() async throws { throw unavailable("The assistant isn't available in this version yet.") }
    func stop() async {}
    func send(text: String) async throws { throw unavailable("The assistant isn't available in this version yet.") }
    func states() -> AsyncStream<VoiceState> { just(.idle) }
    func audioLevels() -> AsyncStream<Double> { finished() }
    func transcript() -> AsyncStream<TranscriptLine> { finished() }
    func modes() -> AsyncStream<AssistantMode> { finished() }
}

struct UnavailableContactsImporter: ContactsImporter {
    func pick() async throws -> PickedContact? {
        throw unavailable("Picking from your contacts isn't available yet. Add the person by hand.")
    }
}

struct UnavailablePermissions: PermissionsService {
    func status(of permission: Permission) async -> PermissionStatus { .unavailable }
    func request(_ permission: Permission) async -> PermissionStatus { .unavailable }
}

/// Real: the system's view of the network path. Nothing is sent.
final class NetworkConnectivity: Connectivity {
    private let monitor = NWPathMonitor()
    private let online = Broadcast<Bool>()

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let isOnline = path.status == .satisfied
            Task { @MainActor in self?.online.send(isOnline) }
        }
        monitor.start(queue: DispatchQueue(label: "connectivity"))
    }

    deinit { monitor.cancel() }

    func isOnline() -> AsyncStream<Bool> { online.stream() }
}
