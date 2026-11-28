import Foundation
import RescueMateCore

// The seams between the app and the outside world. Each has a preview implementation (`Preview/`) and,
// until the real one lands, an `Unavailable…` one that says so instead of pretending to work.
// Streams start with the current value where there is one.

/// Thrown by a service that is not available in this build. `message` can be shown as is.
struct ServiceUnavailable: LocalizedError, Equatable {
    var message: String
    var errorDescription: String? { message }
}

// MARK: - Account

struct AuthUser: Equatable, Sendable {
    var id: String
    var email: String?
    var name: String?
}

enum AuthState: Equatable, Sendable {
    case unknown
    case signedOut
    case signedIn(AuthUser)
}

protocol AuthService: Sendable {
    func states() -> AsyncStream<AuthState>
    func signInWithApple() async throws
    func signInWithGoogle() async throws
    func signIn(email: String, password: String) async throws
    func signUp(email: String, password: String) async throws
    func signOut() async throws
    func deleteAccount() async throws
}

/// What `CloudSync` moves: the Firestore documents shared with the Android app.
struct CloudRecord: Equatable, Sendable {
    var user: UserProfile?
    var medical: MedicalProfile?
    var contacts: [EmergencyContact]
}

protocol CloudSync: Sendable {
    func download() async throws -> CloudRecord
    func upload(_ record: CloudRecord) async throws
}

// MARK: - Alerting

/// The one error an `AlertDispatcher` throws for a permanent "no". Anything else it throws (offline,
/// timeout, server error) is treated as transient and retried.
enum AlertDispatchError: Error, Equatable {
    /// `code` is the backend's stable reason ("rate-limited", "too-old", "invalid", "not-found",
    /// "already-ended", "not-alerted", "already-alerting"); `message` is one sentence safe to show.
    case refused(code: String, message: String)
}

/// Every call throws `AlertDispatchError.refused` for a permanent refusal and any other error for a
/// transient failure.
protocol AlertDispatcher: Sendable {
    /// Hands the emergency to the backend, which alerts `circle` at `request.deadline` unless cancelled.
    /// Idempotent per `request.eventID`; a deadline in the past means now.
    func arm(_ request: ArmRequest, senderName: String, circle: [EmergencyContact], medicalSummary: String?) async throws
    /// Refused as "already-alerting" when the circle is already being alerted.
    func cancel(eventID: String) async throws
    func alertNow(eventID: String) async throws
    func updateLocation(eventID: String, _ location: Coordinate) async throws
    func resolve(eventID: String, outcome: EmergencyOutcome) async throws
    /// Live progress of each person in the circle.
    func status(eventID: String) -> AsyncStream<[ContactAttempt]>
}

// MARK: - Sensors

enum LocationAccess: Equatable, Sendable {
    case notDetermined, denied, whileUsing, always
}

protocol LocationService: Sendable {
    func access() -> AsyncStream<LocationAccess>
    /// `always` asks for the upgrade from while-using; iOS requires while-using first.
    func requestAccess(always: Bool) async -> LocationAccess
    func currentLocation() async throws -> Coordinate
    func locations() -> AsyncStream<Coordinate>
    /// Continuous, background-capable updates for an active emergency.
    func setEmergencyTracking(_ isOn: Bool)
}

protocol MotionService: Sendable {
    var isAvailable: Bool { get }
    /// m/s² with gravity included, at 50 Hz or more, monotonic sensor timestamps.
    func accelerations() -> AsyncStream<AccelerationSample>
}

struct HeartRateSensor: Identifiable, Equatable, Sendable {
    var id: String
    var name: String
}

enum SensorConnection: Equatable, Sendable {
    case none
    case connecting(HeartRateSensor)
    case connected(HeartRateSensor)
    /// Was connected and dropped; reconnecting.
    case lost(HeartRateSensor)
}

protocol HeartRateService: Sendable {
    func scan() -> AsyncStream<[HeartRateSensor]>
    func connect(_ sensor: HeartRateSensor) async throws
    func forget() async
    func connection() -> AsyncStream<SensorConnection>
    /// Stays open across disconnects and reconnects; the coordinator subscribes once at launch.
    func heartRates() -> AsyncStream<HeartRateSample>
}

// MARK: - Notifications

enum NotificationAccess: Equatable, Sendable {
    case notDetermined, denied, allowed
}

protocol NotificationService: Sendable {
    func access() async -> NotificationAccess
    func requestAccess() async -> NotificationAccess
    /// The time-sensitive "Alerting your circle now" notification, for when the app is not on screen.
    func scheduleDeadline(at date: Date, eventID: String) async throws
    func cancelEmergencyNotifications() async
    func pushTokens() -> AsyncStream<String>
}

// MARK: - Assistant

enum VoiceState: Equatable, Sendable {
    case idle, connecting, listening, speaking
}

struct TranscriptLine: Identifiable, Equatable, Sendable {
    enum Speaker: Sendable { case person, assistant }
    var id: Int
    var speaker: Speaker
    var text: String
}

protocol VoiceAssistant: Sendable {
    func start() async throws
    func stop() async
    func send(text: String) async throws
    func states() -> AsyncStream<VoiceState>
    /// 0...1.
    func audioLevels() -> AsyncStream<Double>
    func transcript() -> AsyncStream<TranscriptLine>
    func modes() -> AsyncStream<AssistantMode>
}

// MARK: - Contacts and permissions

struct PickedContact: Equatable, Sendable {
    var name: String
    var phoneNumbers: [String]
}

protocol ContactsImporter: Sendable {
    /// `nil` when the person closes the picker.
    func pick() async throws -> PickedContact?
}

enum Permission: String, CaseIterable, Sendable {
    case location, notifications, motion, microphone, bluetooth, contacts
}

enum PermissionStatus: Equatable, Sendable {
    case notDetermined, granted, denied
    /// The device has no such capability, or this build cannot ask.
    case unavailable
}

protocol PermissionsService: Sendable {
    func status(of permission: Permission) async -> PermissionStatus
    func request(_ permission: Permission) async -> PermissionStatus
}

protocol Connectivity: Sendable {
    func isOnline() -> AsyncStream<Bool>
}
