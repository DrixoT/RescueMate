import Foundation
import RescueMateCore
import UIKit
import UserNotifications

final class LiveNotificationService: NotificationService {
    private static let deadlinePrefix = "rescuemate.emergency.deadline."
    /// The countdown's notification: carries "I'm OK".
    static let emergencyCategory = "rescuemate.emergency"
    /// Once alerting has begun: no actions. Tapping opens the alerting screen, where the all-clear is a slide.
    static let alertingCategory = "rescuemate.emergency.alerting"
    static let imOKAction = "rescuemate.emergency.imOK"
    private static let eventKey = "eventID"
    private let center = UNUserNotificationCenter.current()
    private let tokens = LiveStreams<String>()
    private let failures = LiveStreams<LiveServiceError>()
    private var latestToken: String?
    private var isRegistering = false
    private var scheduledDeadlines: [String: Date] = [:]
    private var notificationWork: Task<Void, Never>?

    init() {
        // "I'm OK" needs the phone unlocked: a bystander holding a locked phone cannot call off an alert. It
        // opens the app, so a tap that comes too late (alerting has begun) lands on the alerting screen.
        let imOK = UNNotificationAction(identifier: Self.imOKAction, title: "I'm OK",
                                        options: [.authenticationRequired, .foreground])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.emergencyCategory, actions: [imOK], intentIdentifiers: []),
            UNNotificationCategory(identifier: Self.alertingCategory, actions: [], intentIdentifiers: []),
        ])
    }

    /// What a response to one of the emergency notifications asks for. Only the event id is read from it.
    static func action(for response: UNNotificationResponse) -> NotificationAction? {
        let request = response.notification.request
        guard request.identifier.hasPrefix(deadlinePrefix),
              let eventID = request.content.userInfo[eventKey] as? String,
              request.identifier == deadlinePrefix + eventID else { return nil }
        switch response.actionIdentifier {
        case imOKAction where request.content.categoryIdentifier == emergencyCategory: return .imOK(eventID: eventID)
        case UNNotificationDefaultActionIdentifier: return .openEmergency(eventID: eventID)
        default: return nil
        }
    }

    static func isEmergencyNotification(_ notification: UNNotification) -> Bool {
        notification.request.identifier.hasPrefix(deadlinePrefix)
    }

    func access() async -> NotificationAccess {
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined: .notDetermined
        case .denied: .denied
        case .authorized, .provisional, .ephemeral: .allowed
        @unknown default: .denied
        }
    }

    func requestAccess() async -> NotificationAccess {
        let existing = await access()
        guard existing == .notDetermined else { return existing }
        do {
            _ = try await center.requestAuthorization(options: [.alert, .sound, .badge])
        } catch {
            failures.send(.notificationAuthorization)
        }
        return await access()
    }

    func scheduleDeadline(at date: Date, eventID: String) async throws {
        let id = Self.deadlinePrefix + eventID
        guard !eventID.isEmpty, date.timeIntervalSinceReferenceDate.isFinite else {
            throw LiveServiceError.notificationScheduling
        }
        let work = enqueue {
            guard await self.access() == .allowed else { throw LiveServiceError.notificationsDenied }
            guard self.scheduledDeadlines[id] != date else { return }
            let delivered = await self.center.deliveredNotifications()
            guard !delivered.contains(where: { $0.request.identifier == id }) else { return }

            // Neutral: when it fires the phone cannot know what the server did, or whether anyone was alerted.
            let notice = EmergencyNotice.countdownEnded
            let content = Self.content(title: notice.title, body: notice.body, eventID: eventID)
            let interval = date.timeIntervalSinceNow
            let trigger = interval > 0 ? UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false) : nil
            do {
                try await self.center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
                self.scheduledDeadlines[id] = date
            } catch {
                throw LiveServiceError.notificationScheduling
            }
        }
        try await work.value
    }

    /// Same identifier, so it replaces the deadline notification whether it is still pending or already shown.
    /// Called only with a notice that is true now (`EmergencyState.notice`).
    func show(_ notice: EmergencyNotice, eventID: String) async {
        let id = Self.deadlinePrefix + eventID
        _ = await enqueue {
            guard await self.access() == .allowed else { return }
            let content = Self.content(title: notice.title, body: notice.body, eventID: eventID,
                                       category: Self.alertingCategory)
            try await self.center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }.result
    }

    func cancelEmergencyNotifications(eventID: String) async {
        let id = Self.deadlinePrefix + eventID
        _ = await enqueue { self.remove([id]) }.result
    }

    private static func content(title: String, body: String, eventID: String,
                                category: String = emergencyCategory) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        content.categoryIdentifier = category
        content.userInfo = [eventKey: eventID]
        return content
    }

    private func remove(_ ids: some Collection<String>) {
        let ids = Array(ids)
        guard !ids.isEmpty else { return }
        for id in ids { scheduledDeadlines.removeValue(forKey: id) }
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }

    /// Serializes add and remove calls, including across the notification center's async lookups.
    private func enqueue(_ operation: @MainActor @escaping () async throws -> Void) -> Task<Void, any Error> {
        let previous = notificationWork
        let work = Task {
            await previous?.value
            try await operation()
        }
        notificationWork = Task { _ = await work.result }
        return work
    }

    /// Starts APNs registration on demand. Tokens stay in memory and the current token is replayed
    /// to new subscribers. Cancellation removes the listener while the system registration remains.
    func pushTokens() -> AsyncStream<String> {
        let stream = tokens.stream(initial: latestToken)
        if latestToken == nil, !isRegistering {
            isRegistering = true
            UIApplication.shared.registerForRemoteNotifications()
        }
        return stream
    }

    func registrationSucceeded(deviceToken: Data) {
        isRegistering = false
        guard !deviceToken.isEmpty else {
            registrationFailed()
            return
        }
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        guard latestToken != token else { return }
        latestToken = token
        tokens.send(token)
    }

    func registrationFailed() {
        isRegistering = false
        latestToken = nil
        failures.send(.pushRegistration)
    }

    func notificationFailures() -> AsyncStream<LiveServiceError> { failures.stream() }
}
