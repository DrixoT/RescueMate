import Foundation
import Observation
import RescueMateCore

/// An alert from someone else in the circle, shown over everything until it is closed.
struct IncomingAlert: Identifiable, Equatable {
    var id: String
    var senderName: String
    var kind: TriggerKind
    var location: Coordinate?
    var receivedAt: Date
}

/// One thing that stops RescueMate from working fully, with what fixes it.
struct ReadinessItem: Identifiable, Equatable {
    enum Kind: Hashable { case noContacts, offline, location, notifications, motion, sensor }
    enum Fix: Equatable {
        case addContact
        case allow(Permission)
        case openSettings
        case connectSensor
    }

    var id: Kind
    var title: String
    var detail: String
    /// `nil` when nothing on this device can fix it (the capability is not available in this build).
    var fix: Fix?
}

/// The app's state: session, saved data, readiness, navigation, and the emergency coordinator.
@Observable
final class AppModel {
    enum Phase: Equatable { case loading, onboarding, signIn, setup, main }

    let env: AppEnvironment
    let emergency: EmergencyCoordinator

    private(set) var session: AuthState = .unknown
    /// Profile, medical details, circle, settings and history. Its `emergency` and `outbox` fields mirror
    /// the coordinator; change data through `update`.
    private(set) var data: AppSnapshot
    /// A problem with saved data, in words for the screen.
    var storageProblem: String?
    private(set) var permissions: [Permission: PermissionStatus] = [:]
    private(set) var isOnline = true
    private(set) var sensor: SensorConnection = .none
    private(set) var location: Coordinate?
    var incomingAlert: IncomingAlert?

    var selectedTab: MainTab = .guard
    var guardPath: [GuardRoute] = []

    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var isWaitingForUnlock = false
    private var isLoaded = false
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var subscriptions: [Task<Void, Never>] = []
    @ObservationIgnored private let screen: DemoScreen?

    init(env: AppEnvironment, screen: DemoScreen? = nil) {
        self.env = env
        self.screen = screen
        data = env.initialSnapshot
        emergency = EmergencyCoordinator(env: env)
        emergency.context = { [unowned self] in
            AlertContext(senderName: data.user?.name ?? "",
                         circle: data.contacts,
                         medicalSummary: data.settings.sharesMedicalDetails ? data.medical.summary : nil,
                         countdownSeconds: data.settings.countdownSeconds)
        }
        emergency.persist = { [unowned self] snapshot in
            data.emergencySnapshot = snapshot
            await save()
        }
        emergency.archive = { [unowned self] record in
            update { data in
                if let index = data.history.firstIndex(where: { $0.id == record.id }) {
                    data.history[index] = record
                } else {
                    data.history.insert(record, at: 0)
                }
            }
        }
        emergency.lastKnownLocation = { [unowned self] in location }
    }

    /// The local number for an ambulance, from the region in Settings ("911", "112", "999"…).
    var emergencyNumber: String { EmergencyNumber.forRegion(Locale.current.region?.identifier) }

    var phase: Phase {
        guard isLoaded, session != .unknown else { return .loading }
        guard data.hasSeenOnboarding else { return .onboarding }
        guard case .signedIn = session else { return .signIn }
        return data.isSetupComplete ? .main : .setup
    }

    /// What is missing, most important first. Empty when everything is ready.
    var readiness: [ReadinessItem] {
        var items: [ReadinessItem] = []
        if data.contacts.isEmpty {
            items.append(ReadinessItem(id: .noContacts, title: "Add someone to your circle",
                                       detail: "Nobody can be alerted until you do.", fix: .addContact))
        }
        if !isOnline {
            items.append(ReadinessItem(id: .offline, title: "You're offline",
                                       detail: "Alerts go out when you're back online. You can still call your circle.",
                                       fix: .openSettings))
        }
        if let item = permissionItem(.location, id: .location, title: "Location is off",
                                     detail: "Your circle won't see where you are.") {
            items.append(item)
        }
        if let item = permissionItem(.notifications, id: .notifications, title: "Notifications are off",
                                     detail: "You won't be warned before your circle is alerted.") {
            items.append(item)
        }
        if data.settings.isFallDetectionOn {
            if !env.motion.isAvailable {
                items.append(ReadinessItem(id: .motion, title: "Fall detection can't run",
                                           detail: "Motion sensing isn't available on this device.", fix: nil))
            } else if let item = permissionItem(.motion, id: .motion, title: "Fall detection is off",
                                                detail: "Allow Motion & Fitness so a fall can be noticed.") {
                items.append(item)
            }
        }
        switch sensor {
        case .none:
            items.append(ReadinessItem(id: .sensor, title: "No heart-rate sensor",
                                       detail: "Connect one to watch for an unusual heart rate.", fix: .connectSensor))
        case .lost(let lost):
            items.append(ReadinessItem(id: .sensor, title: "\(lost.name) disconnected",
                                       detail: "Heart rate isn't being watched until it reconnects.", fix: .connectSensor))
        case .connecting, .connected:
            break
        }
        return items
    }

    private func permissionItem(_ permission: Permission, id: ReadinessItem.Kind, title: String,
                                detail: String) -> ReadinessItem? {
        switch permissions[permission] {
        case .granted, nil: nil
        case .notDetermined: ReadinessItem(id: id, title: title, detail: detail, fix: .allow(permission))
        case .denied: ReadinessItem(id: id, title: title, detail: detail, fix: .openSettings)
        case .unavailable: ReadinessItem(id: id, title: title, detail: detail, fix: nil)
        }
    }

    // MARK: - Lifecycle

    func start() async {
        guard !isStarted else { return }
        isStarted = true
        await load()
        subscribe()
        isLoaded = true
        applySettings()
        if let screen { open(screen) }
        await sceneBecameActive()
    }

    func sceneBecameActive() async {
        if isWaitingForUnlock { await load() }
        emergency.recheckDeadline()
        for permission in Permission.allCases {
            permissions[permission] = await env.permissions.status(of: permission)
        }
        if let current = try? await env.location.currentLocation() { location = current }
    }

    private func load() async {
        isWaitingForUnlock = false
        do {
            data = try await env.store.load() ?? env.initialSnapshot
            storageProblem = nil
        } catch {
            switch error {
            case .unreadable:
                storageProblem = "Your saved details couldn't be read. They've been kept aside and RescueMate started fresh."
            case .inaccessible:
                isWaitingForUnlock = true
                storageProblem = "Your saved details open once this iPhone has been unlocked."
            case .writeFailed(let reason):
                storageProblem = reason
            }
            data = env.initialSnapshot
        }
        emergency.restore(data.emergencySnapshot)
    }

    private func subscribe() {
        let auth = env.auth.states()
        let online = env.connectivity.isOnline()
        let connection = env.heartRate.connection()
        subscriptions = [
            Task { [weak self] in for await state in auth { self?.session = state } },
            Task { [weak self] in
                for await value in online {
                    guard let self else { return }
                    if value && !isOnline { emergency.connectivityRestored() }
                    isOnline = value
                }
            },
            Task { [weak self] in for await value in connection { self?.sensor = value } },
        ]
    }

    // MARK: - Changing data

    /// Changes saved data and saves it. Contacts are renumbered from their order.
    func update(_ change: (inout AppSnapshot) -> Void) {
        change(&data)
        data.contacts = data.contacts.renumbered()
        data.emergencySnapshot = EmergencySnapshot(current: emergency.state, outbox: emergency.outbox)
        applySettings()
        Task { await save() }
    }

    func completeOnboarding() { update { $0.hasSeenOnboarding = true } }
    func completeSetup() { update { $0.isSetupComplete = true } }
    func setProtection(_ isOn: Bool) { update { $0.settings.isProtectionOn = isOn } }

    /// Signs out and removes this person's details from the device.
    func signOut() async throws {
        try await env.auth.signOut()
        update { $0 = AppSnapshot(hasSeenOnboarding: true) }
    }

    func deleteAccount() async throws {
        try await env.auth.deleteAccount()
        update { $0 = AppSnapshot(hasSeenOnboarding: true) }
    }

    private func applySettings() {
        emergency.monitor(protection: data.settings.isProtectionOn, fallDetection: data.settings.isFallDetectionOn)
    }

    /// Saves in order: each save waits for the one before it.
    private func save() async {
        let snapshot = data
        let previous = saving
        let task = Task { [weak self, store = env.store] in
            await previous?.value
            do {
                try await store.save(snapshot)
            } catch {
                self?.storageProblem = "Your latest changes couldn't be saved on this phone."
            }
        }
        saving = task
        await task.value
    }
}
