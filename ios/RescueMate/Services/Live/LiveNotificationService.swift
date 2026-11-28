import Foundation
import UIKit
import UserNotifications

final class LiveNotificationService: NotificationService {
    private static let deadlinePrefix = "rescuemate.emergency.deadline."
    private let center = UNUserNotificationCenter.current()
    private let tokens = LiveStreams<String>()
    private let failures = LiveStreams<LiveServiceError>()
    private var latestToken: String?
    private var isRegistering = false
    private var scheduledDeadlines: [String: Date] = [:]
    private var notificationWork: Task<Void, Never>?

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

            let content = UNMutableNotificationContent()
            content.title = "Alerting your circle now"
            content.body = "Open RescueMate to check your emergency status."
            content.sound = .default
            content.interruptionLevel = .timeSensitive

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

    func cancelDeadline(eventID: String) async {
        let id = Self.deadlinePrefix + eventID
        _ = await enqueue { self.remove([id]) }.result
    }

    func cancelEmergencyNotifications() async {
        _ = await enqueue {
            let pending = await self.center.pendingNotificationRequests().map(\.identifier)
            let delivered = await self.center.deliveredNotifications().map(\.request.identifier)
            let ids = Set(pending + delivered).filter { $0.hasPrefix(Self.deadlinePrefix) }
            self.remove(ids.union(self.scheduledDeadlines.keys))
        }.result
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
