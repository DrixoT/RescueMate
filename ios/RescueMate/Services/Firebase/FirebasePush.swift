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
    nonisolated private struct Device: Encodable, Sendable {
        var platform = "ios"
        var token: String
        var session: String
        /// The account this registration is for; the server refuses it under any other credential.
        var ownerUid: String
    }
    nonisolated private struct Registered: Decodable, Sendable { var deviceId: String }

    /// Attempts per token before giving up until the token rotates or the app next asks (bounded, unlike
    /// Android's endless loop).
    private static let attempts = 5
    /// How long the server keeps a signed-out session, beyond any registration still running for it.
    private static let signedOutLifetime: TimeInterval = 30 * 24 * 60 * 60

    private let backend = Backend()
    private var wantsRegistration = false
    /// Every registration started since the last sign-out, finished or not: a replaced one may still be
    /// running, so sign-out stops and waits for all of them.
    /// ponytail: finished tasks stay listed until sign-out (one per token or retry); prune if that ever grows.
    private var registrations: [Task<Void, Never>] = []
    /// The session sent with every registration (`PushSessions`), kept across launches: signing out records
    /// it as ended on the server before the device record goes, so a registration the server is still running
    /// for it (its client gave up, was cancelled or was killed; the server was not) is refused instead of
    /// recreating the record.
    private var sessions: PushSessions {
        didSet { Self.store(sessions) }
    }
    private static let sessionsKey = "rescuemate.push.sessions"
    /// Closed while an account signs out, so nothing registers it in between (`RegistrationGate`).
    private var gate = RegistrationGate()
    private var authListener: (any NSObjectProtocol)?
    private let state = Broadcast<PushRegistration>(.idle)

    override init() {
        sessions = (UserDefaults.standard.data(forKey: Self.sessionsKey))
            .flatMap { try? JSONDecoder().decode(PushSessions.self, from: $0) } ?? PushSessions()
        super.init()
        Messaging.messaging().delegate = self
        authListener = Auth.auth().addStateDidChangeListener { [weak self] _, user in
            self?.gate.authChanged(to: user?.uid)
        }
    }

    private static func store(_ sessions: PushSessions) {
        guard let data = try? JSONEncoder().encode(sessions) else { return }
        UserDefaults.standard.set(data, forKey: sessionsKey)
    }

    /// The APNs token goes to Messaging by hand: method swizzling is off (`FirebaseAppDelegateProxyEnabled`).
    static func didRegister(apnsToken: Data) {
        guard FirebaseCloud.isConfigured else { return }
        Messaging.messaging().apnsToken = apnsToken
    }

    func register() {
        // A retry (network back, app in front) while this account signs out registers nothing.
        if let uid = try? FirebaseCloud.uid(), !gate.allowsRegistration(of: uid) { return }
        wantsRegistration = true
        state.send(.registering)
        UIApplication.shared.registerForRemoteNotifications()
        if let token = fcmRegistration().registrationToken { send(token) }
    }

    /// Without an APNs token nothing can reach this phone, so the registration has failed: readiness says so
    /// and the next `register()` starts over.
    func apnsRegistrationFailed() {
        guard wantsRegistration else { return }
        for registration in registrations { registration.cancel() }
        state.send(.failed)
    }

    func registration() -> AsyncStream<PushRegistration> { state.stream() }

    func messaging(_ messaging: Messaging, didReceiveRegistrationToken fcmToken: String?) {
        guard wantsRegistration, let fcmToken else { return }
        send(fcmToken)
    }

    /// Registers `token` for the account signed in now, and only as that account.
    private func send(_ token: String) {
        for registration in registrations { registration.cancel() }
        guard let uid = try? FirebaseCloud.uid() else { return state.send(.failed) }
        guard gate.allowsRegistration(of: uid) else { return }
        // Stored (didSet) before the request goes out, so a relaunch still knows which session to sign out.
        let session = sessions.session(for: uid, newID: { UUID().uuidString })
        let device = Device(token: token, session: session.id, ownerUid: uid)
        state.send(.registering)
        registrations.append(Task { [weak self, backend, state] in
            for attempt in 1...Self.attempts {
                do {
                    let _: Registered = try await backend.call("registerDevice", device, sendsAs: { $0 == uid })
                    guard !Task.isCancelled else { return }
                    return state.send(.registered)
                } catch AlertDispatchError.refused(let code, _) {
                    FirebaseCloud.log.error("Push registration refused: \(code, privacy: .public)")
                    guard !Task.isCancelled else { return }
                    // Its session was signed out (a sign-out whose answer was lost) while this account still
                    // wants alerts here: once more with a new session, never again with the old one.
                    if code == Refusal.alreadyEnded, let self, self.wantsRegistration, self.sessions.current == session {
                        self.sessions.refusedAsEnded(session, newID: { UUID().uuidString })
                        return self.send(token)
                    }
                    return state.send(.failed)
                } catch {
                    FirebaseCloud.log.error("Push registration failed (\(attempt, privacy: .public))")
                }
                guard attempt < Self.attempts else { break }
                do { try await Task.sleep(for: .seconds(5 << attempt)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            state.send(.failed)
        })
    }

    /// Records this period's session as signed out (`users/{uid}/signedOutSessions/{session}`), then deletes
    /// `users/{uid}/devices/{id}` (the id is the server's: the token's SHA-256, first 40 hex digits), then the
    /// FCM token itself, so nothing addressed to this account reaches the phone after sign-out.
    func unregister() async throws {
        wantsRegistration = false
        // Held across every wait below: no registration task or session is created until sign-out has failed
        // (released) or the account is really signed out (`RegistrationGate.authChanged`).
        if let uid = try? FirebaseCloud.uid() { gate.beginSignOut(of: uid) }
        do {
            try await endRegistration()
        } catch {
            gate.signOutFailed()
            throw error
        }
    }

    private func endRegistration() async throws {
        // Stopped and waited for, but only so long: a registration's server half can outlive its client, and the
        // signed-out session below is what refuses it.
        let running = registrations
        registrations = []
        for registration in running { registration.cancel() }
        _ = try? await withTimeout(10) { for registration in running { await registration.value } }
        guard let uid = try? FirebaseCloud.uid() else { return state.send(.idle) }
        let db = Firestore.firestore()
        // The current session ends now, before its marker is written: if the answer never comes, the write may
        // still land, so a registration resumed under this account starts a new session instead.
        for session in sessions.beginSignOut(of: uid) {
            let ended = db.document("users/\(uid)/signedOutSessions/\(session.id)")
            let expires = Date.now.addingTimeInterval(Self.signedOutLifetime)
            do {
                try await withTimeout(10) {
                    try await ended.setData(["at": FieldValue.serverTimestamp(), "expiresAt": Timestamp(date: expires)])
                }
            } catch let error as NSError where error.domain == FirestoreErrorDomain
                && FirestoreErrorCode.Code(rawValue: error.code) == .permissionDenied {
                // Already recorded by an earlier try whose answer was lost (it is created once, never changed),
                // or a server without sessions, which refuses nothing for them: either way, on to the device.
                FirebaseCloud.log.notice("Signed-out session not written: permission denied.")
            } catch {
                // Kept on record: the next sign-out writes it again.
                FirebaseCloud.log.error("Signed-out session not written: \((error as NSError).code, privacy: .public)")
                throw Self.signOutNeedsNetwork
            }
            sessions.ended(session)
        }
        guard let token = fcmRegistration().registrationToken else { return state.send(.idle) }
        let id = String(SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined().prefix(40))
        let device = db.document("users/\(uid)/devices/\(id)")
        do {
            try await withTimeout(10) { try await device.delete() }
        } catch {
            FirebaseCloud.log.error("Device removal failed: \((error as NSError).code, privacy: .public)")
            throw Self.signOutNeedsNetwork
        }
        state.send(.idle)
        do {
            try await withTimeout(10) { try await fcmRegistration().deleteRegistrationToken() }
        } catch {
            // The device record is gone, so nothing is addressed to this account any more; a new token comes
            // with the next registration.
            FirebaseCloud.log.notice("FCM token not deleted: \((error as NSError).code, privacy: .public)")
        }
    }

    private static let signOutNeedsNetwork = ServiceUnavailable(
        message: "Connect to the internet to sign out, so this iPhone stops getting this account's alerts.")

    func incomingAlert(ownerUID: String, emergencyID: String) async -> IncomingAlert? {
        guard IncomingEmergency.isUID(ownerUID), IncomingEmergency.isEmergencyID(emergencyID),
              let me = try? FirebaseCloud.uid() else { return nil }
        let document = Firestore.firestore().document("users/\(ownerUID)/emergencies/\(emergencyID)")
        do {
            // Offline it is served from this phone's cache: shown, but not as live (no Medical ID with it).
            let snapshot = try await document.getDocument()
            guard let fields = snapshot.data().map(FirebaseCloud.plain),
                  let emergency = IncomingEmergency(ownerUID: ownerUID, id: emergencyID, fields: fields, viewerUID: me)
            else {
                FirebaseCloud.log.error("An incoming emergency failed validation.")
                return nil
            }
            return IncomingAlert(emergency, isLive: !snapshot.metadata.isFromCache)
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
            // From the server only: a cached copy could outlive the sharing.
            return try await withTimeout(10) {
                try await document.getDocument(source: .server).data().map(FirebaseCloud.plain)
                    .flatMap { IncomingMedical(fields: $0) }
            }
        } catch {
            FirebaseCloud.log.error("Shared medical details unreadable: \((error as NSError).code, privacy: .public)")
            return nil
        }
    }

    func incomingUpdates(ownerUID: String, emergencyID: String) -> AsyncStream<IncomingWatchEvent> {
        AsyncStream { continuation in
            guard IncomingEmergency.isUID(ownerUID), IncomingEmergency.isEmergencyID(emergencyID) else {
                continuation.yield(.lost)
                return continuation.finish()
            }
            let watch = IncomingDocumentWatch(ownerUID: ownerUID, emergencyID: emergencyID, continuation: continuation)
            continuation.onTermination = { _ in Task { @MainActor in watch.stop() } }
            watch.start()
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

/// Follows `users/{ownerUID}/emergencies/{id}` for the open alert screen. Every server read is checked and
/// yielded; a read from this phone's cache, or a failure while it restarts after a growing pause, is
/// `.unverified`; a refusal, a missing document or one that fails a check is `.lost` and ends the stream, as
/// does the sender being safe.
private final class IncomingDocumentWatch {
    private let ownerUID: String
    private let emergencyID: String
    private let continuation: AsyncStream<IncomingWatchEvent>.Continuation
    private var listener: (any ListenerRegistration)?
    private var restart: Task<Void, Never>?
    private var failures = 0
    private var isStopped = false

    init(ownerUID: String, emergencyID: String, continuation: AsyncStream<IncomingWatchEvent>.Continuation) {
        self.ownerUID = ownerUID
        self.emergencyID = emergencyID
        self.continuation = continuation
    }

    func start() {
        guard !isStopped else { return }
        let document = Firestore.firestore().document("users/\(ownerUID)/emergencies/\(emergencyID)")
        // Metadata changes too, so going offline and the server confirming a cached read both arrive.
        listener = document.addSnapshotListener(includeMetadataChanges: true) { [weak self] snapshot, error in
            self?.received(snapshot, error)
        }
    }

    func stop() {
        isStopped = true
        restart?.cancel()
        listener?.remove()
        listener = nil
    }

    private func received(_ snapshot: DocumentSnapshot?, _ error: (any Error)?) {
        guard !isStopped else { return }
        if let error = error as NSError? {
            FirebaseCloud.log.error("Incoming emergency watch failed: \(error.code, privacy: .public)")
            let code = error.domain == FirestoreErrorDomain ? FirestoreErrorCode.Code(rawValue: error.code) : nil
            if code == .permissionDenied || code == .unauthenticated { return end(.lost) }
            listener?.remove()
            listener = nil
            continuation.yield(.unverified)
            return scheduleRestart()
        }
        guard let snapshot else { return }
        guard !snapshot.metadata.isFromCache else {
            continuation.yield(.unverified)
            return
        }
        failures = 0
        guard let me = try? FirebaseCloud.uid(), let fields = snapshot.data().map(FirebaseCloud.plain),
              let emergency = IncomingEmergency(ownerUID: ownerUID, id: emergencyID, fields: fields, viewerUID: me)
        else { return end(.lost) }
        continuation.yield(.server(emergency))
        if !emergency.needsHelp { continuation.finish() }
    }

    private func end(_ event: IncomingWatchEvent) {
        continuation.yield(event)
        continuation.finish()
    }

    private func scheduleRestart() {
        guard !isStopped, restart == nil else { return }
        failures += 1
        let delay = min(Double(1 << min(failures, 6)), 60)
        restart = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled else { return }
            restart = nil
            start()
        }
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
