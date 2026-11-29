import FirebaseFirestore
import Foundation
import RescueMateCore

/// The real dead-man switch: each machine effect is one callable in `functions/`, and progress is a live read
/// of the emergency the server writes. Every mutating call is idempotent per event id, so a retry re-sends
/// the same id and nothing goes out twice.
final class FirebaseAlertDispatcher: AlertDispatcher {
    nonisolated private struct IDRequest: Encodable, Sendable { var id: String }
    nonisolated private struct LocationRequest: Encodable, Sendable { var id: String; var location: ArmPayload.Location }
    nonisolated private struct ResolveRequest: Encodable, Sendable { var id: String; var outcome = "safe" }
    /// `EmergencyResponse`; the app only needs to know the call was accepted.
    nonisolated private struct Reply: Decodable, Sendable { var status: String }

    private let backend = Backend()
    private var watches: [String: ProgressWatch] = [:]

    func arm(_ request: ArmRequest, senderName: String, circle: [EmergencyContact], medical: MedicalProfile?) async throws {
        guard let payload = ArmPayload(request, senderName: senderName, circle: circle, medical: medical,
                                       locale: Locale.current.identifier(.bcp47)) else {
            throw AlertDispatchError.refused(code: "invalid", message: "This kind of alert can't be sent.")
        }
        let _: Reply = try await backend.call("armEmergency", payload)
    }

    func cancel(eventID: String) async throws {
        let _: Reply = try await backend.call("cancelEmergency", IDRequest(id: eventID.lowercased()))
    }

    func alertNow(eventID: String) async throws {
        let _: Reply = try await backend.call("alertNow", IDRequest(id: eventID.lowercased()))
    }

    func updateLocation(eventID: String, _ location: Coordinate) async throws {
        let fix = ArmPayload.Location(latitude: location.latitude, longitude: location.longitude,
                                      accuracy: location.accuracy >= 0 ? location.accuracy : nil)
        let _: Reply = try await backend.call("updateEmergencyLocation",
                                              LocationRequest(id: eventID.lowercased(), location: fix))
    }

    func resolve(eventID: String, outcome: EmergencyOutcome) async throws {
        switch outcome {
        case .cancelled: try await cancel(eventID: eventID)
        case .markedSafe:
            let _: Reply = try await backend.call("resolveEmergency", ResolveRequest(id: eventID.lowercased()))
        }
    }

    func status(eventID: String, circle: [EmergencyContact]) -> AsyncStream<[ContactAttempt]> {
        progress(eventID) { $0.alertProgress(circle: circle) }
    }

    func allClear(eventID: String, circle: [EmergencyContact]) -> AsyncStream<AllClearProgress> {
        progress(eventID) { $0.allClearProgress(circle: circle) }
    }

    private func progress<Value: Equatable & Sendable>(
        _ eventID: String, project: @escaping (ProgressWatch) -> Value?
    ) -> AsyncStream<Value> {
        let id = eventID.lowercased()
        let watch = watches[id] ?? ProgressWatch(eventID: id)
        watches[id] = watch
        return watch.stream(project: project) { [weak self] in self?.watches[id] = nil }
    }
}

/// Listens to `users/{uid}/emergencies/{id}`, its `attempts` and its `private/dispatch` snapshot (the armed
/// contacts, whose order the attempts refer to), and yields the joined progress whenever it changes.
/// A listener error is logged by its code and every listener restarts after a growing pause.
private final class ProgressWatch {
    private let eventID: String
    private var observers: [UUID: (ProgressWatch) -> Void] = [:]
    private var listeners: [any ListenerRegistration] = []
    private var restart: Task<Void, Never>?
    private var failures = 0
    private var isStopped = false

    private var status: String?
    private var failureReason: String?
    private var armedContacts: [EmergencyContact]?
    private var attempts: [RemoteAttempt] = []
    private var attemptsLoaded = false

    init(eventID: String) {
        self.eventID = eventID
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
        guard let uid = try? FirebaseCloud.uid() else { return scheduleRestart() }
        let emergency = Firestore.firestore().document("users/\(uid)/emergencies/\(eventID)")
        listeners = [
            emergency.addSnapshotListener { [weak self] snapshot, error in
                guard let self, self.accept(error) else { return }
                let fields = snapshot?.data() ?? [:]
                status = fields["status"] as? String
                failureReason = fields["failureReason"] as? String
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

    func alertProgress(circle: [EmergencyContact]) -> [ContactAttempt]? {
        guard let status, let armedContacts else { return nil }
        return EmergencyProgress.attempts(status: status, armedPhones: armedContacts.map(\.phone), circle: circle,
                                          attempts: attempts, failureReason: failureReason, at: .now)
    }

    func allClearProgress(circle: [EmergencyContact]) -> AllClearProgress? {
        guard let armedContacts else { return nil }
        // Keep the armed name and number available even if the contact changed after the alert began.
        return AllClearProgress(armedPhones: armedContacts.map(\.phone), circle: circle + armedContacts,
                                attempts: attempts, attemptsLoaded: attemptsLoaded)
    }
}
