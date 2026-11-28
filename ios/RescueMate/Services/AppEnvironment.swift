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
    var push: any CloudPush
    var location: any LocationService
    var motion: any MotionService
    var heartRate: any HeartRateService
    var notifications: any NotificationService
    var assistant: any VoiceAssistant
    var contactsImporter: any ContactsImporter
    var permissions: any PermissionsService
    var connectivity: any Connectivity
    var clock: AppClock

    /// The device services always; the cloud ones only when this build carries a Firebase configuration,
    /// otherwise their `Unavailable…` stand-ins say so in a plain sentence.
    static func live() -> AppEnvironment {
        let device = LiveServices()
        let connectivity = NetworkConnectivity()
        let cloud = FirebaseCloud.isConfigured
        return AppEnvironment(
            store: LocalStore(directory: .applicationSupportDirectory),
            initialSnapshot: AppSnapshot(),
            auth: cloud ? FirebaseAuthService() : UnavailableAuth(),
            cloud: cloud ? FirebaseCloudSync() : UnavailableCloudSync(),
            alerts: cloud ? FirebaseAlertDispatcher() : UnavailableAlertDispatcher(),
            push: cloud ? FirebasePush() : UnavailablePush(),
            location: device.location,
            motion: device.motion,
            heartRate: device.heartRate,
            notifications: device.notifications,
            assistant: SwitchingVoiceAssistant(online: cloud ? OnlineVoiceAssistant() : nil,
                                               onDevice: OnDeviceVoiceAssistant(), connectivity: connectivity),
            contactsImporter: device.contactsImporter,
            permissions: device.permissions,
            connectivity: connectivity,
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
