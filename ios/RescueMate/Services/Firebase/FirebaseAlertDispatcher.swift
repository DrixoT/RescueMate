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
        AsyncStream { continuation in
            let watch = ProgressWatch(eventID: eventID.lowercased(), circle: circle) { continuation.yield($0) }
            watch.start()
            continuation.onTermination = { _ in Task { @MainActor in watch.stop() } }
        }
    }
}

/// Listens to `users/{uid}/emergencies/{id}`, its `attempts` and its `private/dispatch` snapshot (the armed
/// contacts, whose order the attempts refer to), and yields the joined progress whenever it changes.
/// A listener error is logged by its code and every listener restarts after a growing pause.
private final class ProgressWatch {
    private let eventID: String
    private let circle: [EmergencyContact]
    private let emit: ([ContactAttempt]) -> Void
    private var listeners: [any ListenerRegistration] = []
    private var restart: Task<Void, Never>?
    private var failures = 0
    private var isStopped = false

    private var status: String?
    private var failureReason: String?
    private var armedPhones: [String]?
    private var attempts: [RemoteAttempt] = []
    private var last: [ContactAttempt]?

    init(eventID: String, circle: [EmergencyContact], emit: @escaping ([ContactAttempt]) -> Void) {
        self.eventID = eventID
        self.circle = circle
        self.emit = emit
    }

    func start() {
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
                publish()
            },
            emergency.collection("private").document("dispatch").addSnapshotListener { [weak self] snapshot, error in
                guard let self, self.accept(error) else { return }
                let contacts = snapshot?.data()?["contacts"] as? [[String: Any]]
                armedPhones = contacts?.compactMap { $0["phone"] as? String }
                publish()
            },
        ]
    }

    func stop() {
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
        guard let status, let armedPhones,
              let progress = EmergencyProgress.attempts(status: status, armedPhones: armedPhones, circle: circle,
                                                        attempts: attempts, failureReason: failureReason,
                                                        at: .now),
              progress != last else { return }
        last = progress
        emit(progress)
    }
}
