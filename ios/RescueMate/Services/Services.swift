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

/// Every failure is an `AccountError` (or `ServiceUnavailable`); a sheet the person closes throws
/// `CancellationError`, which is not a failure and shows nothing.
protocol AuthService: Sendable {
    /// The single source of who is signed in.
    func states() -> AsyncStream<AuthState>
    func signInWithApple() async throws
    func signInWithGoogle() async throws
    func signIn(email: String, password: String) async throws
    func signUp(email: String, password: String) async throws
    func sendPasswordReset(email: String) async throws
    /// Ends the session on this phone. The caller has already removed the device's push registration.
    func signOut() async throws
    /// Deletes the account and everything stored with it on the server, then signs out.
    func deleteAccount() async throws
    /// Erases what the cloud SDK keeps on this phone for the account that left. After sign-out or deletion,
    /// once nothing of the account still reads or writes; throws when the copy could not be erased.
    func clearCloudCache() async throws
}

/// One account's profile, medical details and circle (`CloudRecord`) in Firestore. Never on the emergency
/// path: the phone's own copy is what an alert uses. Every path is built from `uid`, the account the sync
/// started for, never from whoever is signed in by the time a read or write goes out: after a switch the
/// server's rules refuse it instead of mixing one person's details into another's.
protocol CloudSync: Sendable {
    /// The server's copy, read from the server (not a cache), so an empty answer really is empty.
    func download(for uid: String) async throws -> CloudRecord
    /// Replaces the server's copy with `record`, including removing contacts it no longer has.
    func upload(_ record: CloudRecord, for uid: String) async throws
}

/// Where this device's push registration stands for the signed-in account.
enum PushRegistration: Equatable, Sendable {
    /// Not asked for, or removed at sign-out.
    case idle
    case registering
    /// The server acknowledged this device's token.
    case registered
    /// The server refused it or every retry failed: alerts from other people's emergencies cannot reach this
    /// phone until `register()` succeeds.
    case failed
}

/// This device's registration for pushes, and alerts from other people's emergencies.
protocol CloudPush: Sendable {
    /// Sends this device's push token for the signed-in account, now and whenever it rotates, with
    /// bounded retries. Calling it again after `failed` starts the retries over.
    func register()
    /// APNs could not register this device: nothing can reach it, so the registration is `failed` until
    /// `register()` is asked again.
    func apnsRegistrationFailed()
    /// Where the registration stands, starting with now.
    func registration() -> AsyncStream<PushRegistration>
    /// Removes this device's registration, so the account's alerts stop reaching this phone. Before sign-out;
    /// throws when the server could not be told, so the caller does not sign out with the device still listed.
    func unregister() async throws
    /// Someone else's emergency, read by path and checked, after their push arrived or was tapped. `nil` when
    /// it cannot be read, fails a check, or no longer needs help. Not live when served from this phone's cache.
    func incomingAlert(ownerUID: String, emergencyID: String) async -> IncomingAlert?
    /// The medical details that person shared with this alert, read from the server (never a cache). `nil`
    /// when they shared none, or once the emergency is no longer alerting (the server refuses the read then);
    /// never worth waiting for.
    func incomingMedical(ownerUID: String, emergencyID: String) async -> IncomingMedical?
    /// Follows that emergency while its alert is open (`IncomingWatchEvent`): each checked server read, its
    /// location included; `.unverified` while only a cached read is available or it is reconnecting; `.lost`
    /// once it can no longer be read. Ends after `.lost`, once they are safe, or when the consumer stops.
    func incomingUpdates(ownerUID: String, emergencyID: String) -> AsyncStream<IncomingWatchEvent>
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
/// transient failure, and returns the server's state after it (`EmergencyReply`), which the caller checks.
/// Each goes out only as `owner` (`request.ownerUID` for an arm), the account the emergency belongs to
/// (`EmergencyAccount`): signed in as anyone else, or with no owner known, it throws a transient error.
protocol AlertDispatcher: Sendable {
    /// Hands the emergency to the backend, which alerts `circle` at `request.deadline` unless cancelled.
    /// Idempotent per `request.eventID`; a deadline in the past means now. `medical` is `nil` when the
    /// person does not share their medical details.
    func arm(_ request: ArmRequest, senderName: String, circle: [EmergencyContact],
             medical: MedicalProfile?) async throws -> EmergencyReply
    /// Refused as "already-alerting" when the circle is already being alerted.
    func cancel(eventID: String, owner: String?) async throws -> EmergencyReply
    func alertNow(eventID: String, owner: String?) async throws -> EmergencyReply
    func updateLocation(eventID: String, owner: String?, _ location: Coordinate) async throws
    func resolve(eventID: String, owner: String?, outcome: EmergencyOutcome) async throws -> EmergencyReply
    /// Live progress of each person in the circle, named from `circle`, and the emergency's end once the
    /// server cancels or resolves it (here or on another device). Yields once the backend is alerting (also
    /// when its clock reached the deadline first) and when it gave up; ends when the consumer stops.
    func status(eventID: String, owner: String?, circle: [EmergencyContact]) -> AsyncStream<EmergencyProgress.Update>
    /// Live progress of the all-clear texts after the backend accepts marking the emergency safe.
    func allClear(eventID: String, owner: String?, circle: [EmergencyContact]) -> AsyncStream<AllClearProgress>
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
    /// `false` when the person granted only an approximate location ("Precise Location" off).
    func isPrecise() -> AsyncStream<Bool>
    /// Continuous, background-capable updates for an active emergency.
    func setEmergencyTracking(_ isOn: Bool)
}

protocol MotionService: Sendable {
    var isAvailable: Bool { get }
    /// m/s² with gravity included, at 50 Hz or more, monotonic sensor timestamps.
    func accelerations() -> AsyncStream<AccelerationSample>
    /// Yields each time the sensor stops delivering samples although it may run (a permission problem is
    /// `PermissionsService`'s). Samples arriving again on `accelerations()` mean it recovered.
    func failures() -> AsyncStream<Void>
}

struct HeartRateSensor: Identifiable, Equatable, Sendable {
    var id: String
    var name: String
}

enum BluetoothRadio: Equatable, Sendable {
    /// On, or not known yet.
    case ready
    case off, unauthorized, unsupported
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
    func radio() -> AsyncStream<BluetoothRadio>
    /// Stays open across disconnects and reconnects; the coordinator subscribes once at launch. `nil` means
    /// the signal was lost (disconnected, or the strap lost skin contact): no number is current any more.
    func heartRates() -> AsyncStream<HeartRateSample?>
}

// MARK: - Notifications

enum NotificationAccess: Equatable, Sendable {
    case notDetermined, denied, allowed
}

protocol NotificationService: Sendable {
    func access() async -> NotificationAccess
    func requestAccess() async -> NotificationAccess
    /// The time-sensitive "Your RescueMate countdown ended" notification, for when the app is not on screen. It
    /// carries an "I'm OK" action (`NotificationAction.imOK`) with `eventID`, which needs the phone unlocked
    /// and cancels only while that countdown is still running.
    func scheduleDeadline(at date: Date, eventID: String) async throws
    /// Once alerting: replaces that event's notification with `notice` (`EmergencyState.notice`), which has no
    /// actions; tapping it opens the alerting screen. The scheduled one says only that the countdown ended.
    func show(_ notice: EmergencyNotice, eventID: String) async
    /// Removes that event's notifications, pending and delivered.
    func cancelEmergencyNotifications(eventID: String) async
    func pushTokens() -> AsyncStream<String>
}

/// What a tapped notification asks for. Built from the notification's ids only; the receiver checks them
/// against its own state before acting.
enum NotificationAction: Equatable, Sendable {
    /// "I'm OK" on the deadline notification of `eventID`. Acted on only while that countdown is running.
    case imOK(eventID: String)
    /// The person's own emergency notification was opened.
    case openEmergency(eventID: String)
    /// A push about someone else's emergency.
    case incoming(ownerUID: String, emergencyID: String)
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

/// Where the person's speech goes, so the screens can say it truthfully in each mode.
enum SpeechDestination: Equatable, Sendable {
    /// Recognition, the answer and the voice all run on this iPhone: nothing leaves it.
    case staysOnDevice
    /// Audio and transcript are sent to the voice provider `name` to produce the answer.
    case voiceProvider(name: String)
}

extension AssistantMode {
    var speechDestination: SpeechDestination {
        switch self {
        case .onDevice: .staysOnDevice
        case .online: .voiceProvider(name: "ElevenLabs")
        }
    }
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
    case location, notifications, motion, microphone, speech, bluetooth, contacts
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
