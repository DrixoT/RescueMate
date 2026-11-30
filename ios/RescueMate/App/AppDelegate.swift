import os
import UIKit
import UserNotifications

/// APNs registration and the one `UNUserNotificationCenter` delegate. Every notification becomes a
/// `NotificationAction` built from its ids alone, which `AppModel` checks before acting.
final class AppDelegate: NSObject, UIApplicationDelegate, @preconcurrency UNUserNotificationCenterDelegate {
    /// Set by `RescueMateApp` before launch finishes. Actions that arrive earlier wait for it.
    static var model: AppModel? {
        didSet { for action in pending { model?.handle(action) }; pending = [] }
    }
    private static var pending: [NotificationAction] = []
    private let log = Logger(subsystem: "com.drixot.rescuemate.ios", category: "notifications")

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        FirebasePush.didRegister(apnsToken: deviceToken)
        liveNotifications?.registrationSucceeded(deviceToken: deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        log.error("Remote notification registration failed: \((error as NSError).code, privacy: .public)")
        liveNotifications?.registrationFailed()
        Self.model?.env.push.apnsRegistrationFailed()
    }

    /// The person's own emergency is already on screen; someone else's shows as a banner and opens.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions {
        guard !LiveNotificationService.isEmergencyNotification(notification) else { return [] }
        guard let action = FirebasePush.incoming(from: notification.request.content.userInfo) else {
            return [.banner, .list, .sound]
        }
        Self.route(action)
        return [.banner, .list, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let action = LiveNotificationService.action(for: response)
            ?? FirebasePush.incoming(from: response.notification.request.content.userInfo) else { return }
        Self.route(action)
    }

    private var liveNotifications: LiveNotificationService? {
        Self.model?.env.notifications as? LiveNotificationService
    }

    private static func route(_ action: NotificationAction) {
        if let model { model.handle(action) } else { pending.append(action) }
    }
}
