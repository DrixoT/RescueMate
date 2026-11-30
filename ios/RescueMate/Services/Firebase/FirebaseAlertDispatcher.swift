import FirebaseFirestore
import Foundation
import RescueMateCore

/// The real dead-man switch: each machine effect is one callable in `functions/`, and progress is a live read
/// of the emergency the server writes. Every mutating call is idempotent per event id, so a retry re-sends
/// the same id and nothing goes out twice. Every call and read goes out only as the emergency's owner, and
/// every call names that owner (`ownerUid`) for the server to check against the token it was sent with.
final class FirebaseAlertDispatcher: AlertDispatcher {
    private let backend = Backend()
    private var watches: [String: ProgressWatch] = [:]

    func arm(_ request: ArmRequest, senderName: String, circle: [EmergencyContact],
             medical: MedicalProfile?) async throws -> EmergencyReply {
        guard let payload = ArmPayload(request, senderName: senderName, circle: circle, medical: medical,
                                       locale: Locale.current.identifier(.bcp47)) else {
            throw AlertDispatchError.refused(code: "invalid", message: "This kind of alert can't be sent.")
        }
        return try await backend.call("armEmergency", payload, sendsAs: Self.only(request.ownerUID))
    }

    func cancel(eventID: String, owner: String?) async throws -> EmergencyReply {
        try await backend.call("cancelEmergency", EmergencyCall(id: eventID, owner: owner), sendsAs: Self.only(owner))
    }

    func alertNow(eventID: String, owner: String?) async throws -> EmergencyReply {
        try await backend.call("alertNow", EmergencyCall(id: eventID, owner: owner), sendsAs: Self.only(owner))
    }

    func updateLocation(eventID: String, owner: String?, _ location: Coordinate) async throws {
        let fix = ArmPayload.Location(latitude: location.latitude, longitude: location.longitude,
                                      accuracy: location.accuracy >= 0 ? location.accuracy : nil)
        let _: EmergencyReply = try await backend.call("updateEmergencyLocation",
                                                       EmergencyCall(id: eventID, owner: owner, location: fix),
                                                       sendsAs: Self.only(owner))
    }

    func resolve(eventID: String, owner: String?, outcome: EmergencyOutcome) async throws -> EmergencyReply {
        switch outcome {
        case .cancelled:
            return try await cancel(eventID: eventID, owner: owner)
        case .markedSafe:
            return try await backend.call("resolveEmergency", EmergencyCall.resolve(id: eventID, owner: owner),
                                          sendsAs: Self.only(owner))
        }
    }

    func status(eventID: String, owner: String?, circle: [EmergencyContact]) -> AsyncStream<EmergencyProgress.Update> {
        progress(eventID, owner: owner) { $0.alertProgress(circle: circle) }
    }

    func allClear(eventID: String, owner: String?, circle: [EmergencyContact]) -> AsyncStream<AllClearProgress> {
        progress(eventID, owner: owner) { $0.allClearProgress(circle: circle) }
    }

    nonisolated private static func only(_ owner: String?) -> @Sendable (String) -> Bool {
        { EmergencyAccount.maySend(as: owner, signedIn: $0) }
    }

    private func progress<Value: Equatable & Sendable>(
        _ eventID: String, owner: String?, project: @escaping (ProgressWatch) -> Value?
    ) -> AsyncStream<Value> {
        let id = eventID.lowercased()
        let watch = watches[id] ?? ProgressWatch(eventID: id, owner: owner)
        watches[id] = watch
        return watch.stream(project: project) { [weak self] in self?.watches[id] = nil }
    }
}

/// Listens to `users/{uid}/emergencies/{id}`, its `attempts` and its `private/dispatch` snapshot (the armed
/// contacts, whose order the attempts refer to), and yields the joined progress whenever it changes.
/// A listener error is logged by its code and every listener restarts after a growing pause. It listens only
/// while signed in as the emergency's owner, and waits (restarting) otherwise; a listener left on the owner's
/// path after a switch fails on permissions and restarts the same way.
private final class ProgressWatch {
    private let eventID: String
    private let owner: String?
    private var observers: [UUID: (ProgressWatch) -> Void] = [:]
    private var listeners: [any ListenerRegistration] = []
    private var restart: Task<Void, Never>?
    private var failures = 0
    private var isStopped = false

    private var status: String?
    private var failureReason: String?
    private var firstResponse: EmergencyProgress.FirstResponse?
    private var armedContacts: [EmergencyContact]?
    private var attempts: [RemoteAttempt] = []
    private var attemptsLoaded = false

    init(eventID: String, owner: String?) {
        self.eventID = eventID
        self.owner = owner
    }

    func stream<Value: Equatable & Sendable>(project: @escaping (ProgressWatch) -> Value?,
                                            onIdle: @escaping @MainActor () -> Void) -> AsyncStream<Value> {
        let (stream, continuation) = AsyncStream.makeStream(of: Value.self)
        let key = UUID()
        let needsStart = observers.isEmpty
        var last: Value?
        let observe: (ProgressWatch) -> Void = { watch in
            guard let value = project(watch), value != last else { return }
            last = value
            continuation.yield(value)
        }
        observers[key] = observe
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.observers[key] = nil
                if self.observers.isEmpty {
                    self.stop()
                    onIdle()
                }
            }
        }
        observe(self)
        if needsStart { start() }
        return stream
    }

    private func start() {
        guard !isStopped else { return }
        // With no owner known yet (nobody held the details at the trigger) it reads as whoever is signed in:
        // a read under another account finds nothing, and only sending carries someone's details.
        guard let uid = try? FirebaseCloud.uid(), owner == nil || owner == uid else { return scheduleRestart() }
        let emergency = Firestore.firestore().document("users/\(uid)/emergencies/\(eventID)")
        listeners = [
            emergency.addSnapshotListener { [weak self] snapshot, error in
                guard let self, self.accept(error) else { return }
                let fields = snapshot?.data() ?? [:]
                status = fields["status"] as? String
                failureReason = fields["failureReason"] as? String
                firstResponse = EmergencyProgress.FirstResponse(FirebaseCloud.plain(fields))
                publish()
            },
            emergency.collection("attempts").addSnapshotListener { [weak self] snapshot, error in
                guard let self, self.accept(error) else { return }
                attempts = snapshot?.documents.compactMap { RemoteAttempt(FirebaseCloud.plain($0.data())) } ?? []
                attemptsLoaded = snapshot != nil
                publish()
            },
            emergency.collection("private").document("dispatch").addSnapshotListener { [weak self] snapshot, error in
                guard let self, self.accept(error) else { return }
                let contacts = snapshot?.data()?["contacts"] as? [[String: Any]]
                armedContacts = contacts?.enumerated().map { index, fields in
                    EmergencyContact(id: "armed-\(index)", name: fields["name"] as? String ?? "A contact",
                                     phone: fields["phone"] as? String ?? "",
                                     relationship: fields["relationship"] as? String ?? "")
                }
                publish()
            },
        ]
    }

    private func stop() {
        isStopped = true
        restart?.cancel()
        detach()
    }

    private func detach() {
        for listener in listeners { listener.remove() }
        listeners = []
    }

    /// `false` (and a restart scheduled) when a listener failed.
    private func accept(_ error: (any Error)?) -> Bool {
        guard !isStopped else { return false }
        guard let error else {
            failures = 0
            return true
        }
        FirebaseCloud.log.error("Progress listener failed: \((error as NSError).code, privacy: .public)")
        detach()
        scheduleRestart()
        return false
    }

    private func scheduleRestart() {
        guard !isStopped, restart == nil else { return }
        failures += 1
        let delay = min(Double(1 << min(failures, 5)), 30)
        restart = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled else { return }
            restart = nil
            start()
        }
    }

    private func publish() {
        for observe in observers.values { observe(self) }
    }

    func alertProgress(circle: [EmergencyContact]) -> EmergencyProgress.Update? {
        guard let status else { return nil }
        return EmergencyProgress.update(status: status, armedPhones: armedContacts?.map(\.phone), circle: circle,
                                        attempts: attempts, failureReason: failureReason,
                                        firstResponse: firstResponse, at: .now)
    }

    func allClearProgress(circle: [EmergencyContact]) -> AllClearProgress? {
        guard let armedContacts else { return nil }
        // Keep the armed name and number available even if the contact changed after the alert began.
        return AllClearProgress(armedPhones: armedContacts.map(\.phone), circle: circle + armedContacts,
                                attempts: attempts, attemptsLoaded: attemptsLoaded)
    }
}
