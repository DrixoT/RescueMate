import CryptoKit
import FirebaseAuth
import FirebaseFirestore
import FirebaseMessaging
import Foundation
import RescueMateCore
import UIKit

/// This device's FCM registration (`registerDevice`), and other people's emergencies read by path once a push
/// names them. The push payload is trusted for its two ids and nothing else.
final class FirebasePush: NSObject, CloudPush, @preconcurrency MessagingDelegate {
    nonisolated private struct Device: Encodable, Sendable { var platform = "ios"; var token: String }
    nonisolated private struct Registered: Decodable, Sendable { var deviceId: String }

    /// Attempts per token before giving up until the token rotates or the app next asks (bounded, unlike
    /// Android's endless loop).
    private static let attempts = 5

    private let backend = Backend()
    private var wantsRegistration = false
    private var registration: Task<Void, Never>?

    override init() {
        super.init()
        Messaging.messaging().delegate = self
    }

    /// The APNs token goes to Messaging by hand: method swizzling is off (`FirebaseAppDelegateProxyEnabled`).
    static func didRegister(apnsToken: Data) {
        guard FirebaseCloud.isConfigured else { return }
        Messaging.messaging().apnsToken = apnsToken
    }

    func register() {
        wantsRegistration = true
        UIApplication.shared.registerForRemoteNotifications()
        if let token = fcmRegistration().registrationToken { send(token) }
    }

    func messaging(_ messaging: Messaging, didReceiveRegistrationToken fcmToken: String?) {
        guard wantsRegistration, let fcmToken else { return }
        send(fcmToken)
    }

    private func send(_ token: String) {
        registration?.cancel()
        registration = Task { [backend] in
            for attempt in 1...Self.attempts {
                do {
                    let _: Registered = try await backend.call("registerDevice", Device(token: token))
                    return
                } catch AlertDispatchError.refused(let code, _) {
                    return FirebaseCloud.log.error("Push registration refused: \(code, privacy: .public)")
                } catch {
                    FirebaseCloud.log.error("Push registration failed (\(attempt, privacy: .public))")
                }
                do { try await Task.sleep(for: .seconds(5 << attempt)) } catch { return }
            }
        }
    }

    /// Deletes `users/{uid}/devices/{id}` (the id is the server's: the token's SHA-256, first 40 hex digits),
    /// then the FCM token itself, so nothing addressed to this account reaches the phone after sign-out.
    func unregister() async throws {
        wantsRegistration = false
        // A registration already on its way could land after the removal below and recreate the device
        // record, so this account's alerts would keep coming: let it finish (or stop) first.
        let inFlight = registration
        registration = nil
        inFlight?.cancel()
        await inFlight?.value
        guard let uid = try? FirebaseCloud.uid(), let token = fcmRegistration().registrationToken else { return }
        let id = String(SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined().prefix(40))
        let device = Firestore.firestore().document("users/\(uid)/devices/\(id)")
        do {
            try await withTimeout(10) { try await device.delete() }
        } catch {
            FirebaseCloud.log.error("Device removal failed: \((error as NSError).code, privacy: .public)")
            throw ServiceUnavailable(message: "Connect to the internet to sign out, so this iPhone stops getting "
                + "this account's alerts.")
        }
        do {
            try await withTimeout(10) { try await fcmRegistration().deleteRegistrationToken() }
        } catch {
            // The device record is gone, so nothing is addressed to this account any more; a new token comes
            // with the next registration.
            FirebaseCloud.log.notice("FCM token not deleted: \((error as NSError).code, privacy: .public)")
        }
    }

    func incomingAlert(ownerUID: String, emergencyID: String) async -> IncomingAlert? {
        guard IncomingEmergency.isUID(ownerUID), IncomingEmergency.isEmergencyID(emergencyID),
              let me = try? FirebaseCloud.uid() else { return nil }
        let document = Firestore.firestore().document("users/\(ownerUID)/emergencies/\(emergencyID)")
        do {
            guard let fields = try await document.getDocument().data().map(FirebaseCloud.plain),
                  let emergency = IncomingEmergency(ownerUID: ownerUID, id: emergencyID, fields: fields, viewerUID: me)
            else {
                FirebaseCloud.log.error("An incoming emergency failed validation.")
                return nil
            }
            guard emergency.needsHelp else { return nil }
            return IncomingAlert(id: emergency.id, ownerUID: emergency.ownerUID, senderName: emergency.senderName, kind: emergency.kind,
                                 location: emergency.location, receivedAt: .now)
        } catch {
            FirebaseCloud.log.error("Incoming emergency unreadable: \((error as NSError).code, privacy: .public)")
            return nil
        }
    }

    func incomingMedical(ownerUID: String, emergencyID: String) async -> IncomingMedical? {
        guard IncomingEmergency.isUID(ownerUID), IncomingEmergency.isEmergencyID(emergencyID) else { return nil }
        let document = Firestore.firestore().document("users/\(ownerUID)/emergencies/\(emergencyID)/shared/medical")
        do {
            // Absent when nothing was shared; refused once the emergency is over. Both mean nothing to show.
            return try await withTimeout(10) {
                try await document.getDocument().data().map(FirebaseCloud.plain).flatMap { IncomingMedical(fields: $0) }
            }
        } catch {
            FirebaseCloud.log.error("Shared medical details unreadable: \((error as NSError).code, privacy: .public)")
            return nil
        }
    }

    func incomingResolved(ownerUID: String, emergencyID: String) -> AsyncStream<Void> {
        AsyncStream { continuation in
            guard IncomingEmergency.isUID(ownerUID), IncomingEmergency.isEmergencyID(emergencyID) else {
                return continuation.finish()
            }
            let document = Firestore.firestore().document("users/\(ownerUID)/emergencies/\(emergencyID)")
            // Removed once, from the stream's termination; `remove()` is safe from any thread.
            nonisolated(unsafe) let listener = document.addSnapshotListener { snapshot, error in
                if let error {
                    FirebaseCloud.log.error("Incoming emergency watch ended: \((error as NSError).code, privacy: .public)")
                    return continuation.finish()
                }
                guard snapshot?.data()?["status"] as? String == "resolved" else { return }
                continuation.yield()
                continuation.finish()
            }
            continuation.onTermination = { _ in listener.remove() }
        }
    }

    /// The two ids of an `emergencyAlert` push; `nil` for anything else.
    static func incoming(from userInfo: [AnyHashable: Any]) -> NotificationAction? {
        guard userInfo["kind"] as? String == "emergencyAlert",
              let owner = userInfo["ownerUid"] as? String, let id = userInfo["emergencyId"] as? String,
              IncomingEmergency.isUID(owner), IncomingEmergency.isEmergencyID(id) else { return nil }
        return .incoming(ownerUID: owner, emergencyID: id)
    }
}

/// ponytail: `registerDevice` and the backend's multicast send address devices by FCM registration token, which
/// Firebase deprecates (since 12.18) in favour of installation-id registration (`register(completion:)`). The two
/// token calls sit behind this one witness so they move together with the backend; nothing else touches them.
nonisolated protocol RegistrationToken {
    var registrationToken: String? { get }
    func deleteRegistrationToken() async throws
}

/// Typed as the protocol so the deprecated members are reached only through it.
nonisolated func fcmRegistration() -> any RegistrationToken { Messaging.messaging() }

extension Messaging: RegistrationToken {
    @available(*, deprecated, message: "Token-based FCM; see RegistrationToken.")
    nonisolated var registrationToken: String? { fcmToken }

    @available(*, deprecated, message: "Token-based FCM; see RegistrationToken.")
    nonisolated func deleteRegistrationToken() async throws { try await deleteToken() }
}
