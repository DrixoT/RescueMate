import Foundation
import RescueMateCore

/// One of each service. `.live` is what ships; `.preview` is the sample persona for previews, UI tests and
/// screenshots, reachable in a Release build only through the `-demo` launch argument.
struct AppEnvironment {
    var store: LocalStore
    /// What a fresh install starts with when the store is empty.
    var initialSnapshot: AppSnapshot
    var auth: any AuthService
    var cloud: any CloudSync
    var alerts: any AlertDispatcher
    var location: any LocationService
    var motion: any MotionService
    var heartRate: any HeartRateService
    var notifications: any NotificationService
    var assistant: any VoiceAssistant
    var contactsImporter: any ContactsImporter
    var permissions: any PermissionsService
    var connectivity: any Connectivity
    var clock: AppClock

    static func live() -> AppEnvironment {
        AppEnvironment(
            store: LocalStore(directory: .applicationSupportDirectory),
            initialSnapshot: AppSnapshot(),
            auth: UnavailableAuth(),
            cloud: UnavailableCloudSync(),
            alerts: UnavailableAlertDispatcher(),
            location: UnavailableLocation(),
            motion: UnavailableMotion(),
            heartRate: UnavailableHeartRate(),
            notifications: UnavailableNotifications(),
            assistant: UnavailableVoiceAssistant(),
            contactsImporter: UnavailableContactsImporter(),
            permissions: UnavailablePermissions(),
            connectivity: NetworkConnectivity(),
            clock: .live
        )
    }
}

/// The emergency flow's only source of time, so tests can drive it.
nonisolated struct AppClock: Sendable {
    var now: @Sendable () -> Date
    var sleep: @Sendable (Duration) async throws -> Void

    static let live = AppClock(now: Date.init, sleep: { try await Task.sleep(for: $0) })
}
