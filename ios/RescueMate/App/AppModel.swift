import Foundation
import Observation
import os
import RescueMateCore

/// An alert from someone else in the circle, shown over everything until it is closed.
struct IncomingAlert: Identifiable, Equatable {
    var id: String
    /// The sender's account, verified by the server read. The call-back number comes from the contact linked
    /// to it, never from a name.
    var ownerUID: String
    var senderName: String
    var kind: TriggerKind
    var location: Coordinate?
    var receivedAt: Date
    /// What they chose to share for this alert; loaded after the alert is on screen, so it may arrive late.
    /// Cleared when they mark themselves safe: it is shared for as long as they need help.
    var medical: IncomingMedical?
    /// They marked themselves safe while this alert was open.
    var isResolved = false
}

/// One thing that stops RescueMate from working fully, with what fixes it.
struct ReadinessItem: Identifiable, Equatable {
    /// Approximate location is a `.location` item (it applies only once location is allowed), and a failed
    /// backup an `.offline` one (shown only while online), so each kind appears at most once.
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
    private(set) var bluetooth: BluetoothRadio = .ready
    private(set) var isLocationPrecise = true
    /// `false` after the last cloud sync failed. The phone's copy is still what alerts use.
    private(set) var isBackedUp = true
    private(set) var location: Coordinate?
    var incomingAlert: IncomingAlert? {
        didSet { if incomingAlert?.id != oldValue?.id { incomingWatch?.cancel() } }
    }
    @ObservationIgnored private var incomingWatch: Task<Void, Never>?

    var selectedTab: MainTab = .guard
    var guardPath: [GuardRoute] = []

    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var isWaitingForUnlock = false
    private var isLoaded = false
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var subscriptions: [Task<Void, Never>] = []
    @ObservationIgnored private var syncing: Task<Void, Never>?
    @ObservationIgnored private let screen: DemoScreen?
    @ObservationIgnored private let log = Logger(subsystem: "com.drixot.rescuemate.ios", category: "account")

    init(env: AppEnvironment, screen: DemoScreen? = nil) {
        self.env = env
        self.screen = screen
        data = env.initialSnapshot
        emergency = EmergencyCoordinator(env: env)
        emergency.context = { [unowned self] in
            AlertContext(senderName: data.user?.name ?? "",
                         circle: data.contacts,
                         medical: data.settings.sharesMedicalDetails ? data.medical : nil,
                         countdownSeconds: data.settings.countdownSeconds,
                         account: data.account)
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
        // A cached fix older than the live service's bound would show the circle a place the person has left.
        emergency.lastKnownLocation = { [unowned self] in
            location.flatMap { $0.isFresh(at: env.clock.now()) ? $0 : nil }
        }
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
        if permissions[.location] == .granted, !isLocationPrecise {
            items.append(ReadinessItem(id: .location, title: "Precise location is off",
                                       detail: "Your circle would only see a rough area, not where you are.",
                                       fix: .openSettings))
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
        // A sensor is optional: never having paired one is not a problem (the heart-rate tile says how to).
        // Losing a paired one, or the Bluetooth it needs, is.
        switch (sensor, bluetooth) {
        case (.none, _):
            break
        case (_, .off):
            items.append(ReadinessItem(id: .sensor, title: "Bluetooth is off",
                                       detail: "Turn it on in Control Center so your heart-rate sensor can connect.",
                                       fix: nil))
        case (_, .unauthorized):
            items.append(ReadinessItem(id: .sensor, title: "Bluetooth is off for RescueMate",
                                       detail: "Allow Bluetooth so your heart-rate sensor can connect.", fix: .openSettings))
        case (_, .unsupported):
            items.append(ReadinessItem(id: .sensor, title: "Bluetooth isn't available",
                                       detail: "This iPhone can't connect to a heart-rate sensor.", fix: nil))
        case (.lost(let lost), .ready):
            items.append(ReadinessItem(id: .sensor, title: "\(lost.name) disconnected",
                                       detail: "Heart rate isn't being watched until it reconnects.", fix: .connectSensor))
        case (.connecting, .ready), (.connected, .ready):
            break
        }
        if case .signedIn = session, !isBackedUp, isOnline {
            items.append(ReadinessItem(id: .offline, title: "Not backed up yet",
                                       detail: "Your details are safe on this iPhone and back up when your account can be reached.",
                                       fix: nil))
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
        if !isBackedUp || data.hasUnsyncedChanges { scheduleSync(after: .zero) }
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
        let radio = env.heartRate.radio()
        let precise = env.location.isPrecise()
        subscriptions = [
            Task { [weak self] in for await state in auth { self?.sessionChanged(state) } },
            Task { [weak self] in
                for await value in online {
                    guard let self else { return }
                    if value && !isOnline {
                        emergency.connectivityRestored()
                        if !isBackedUp || data.hasUnsyncedChanges { scheduleSync(after: .seconds(1)) }
                    }
                    isOnline = value
                }
            },
            Task { [weak self] in for await value in connection { self?.sensor = value } },
            Task { [weak self] in for await value in radio { self?.bluetooth = value } },
            Task { [weak self] in for await value in precise { self?.isLocationPrecise = value } },
        ]
    }

    /// A newly signed-in account registers this device and syncs. Decided before the session is installed:
    /// the details on this phone are bound to their account at sign-in, synced or not, and a different
    /// account never sees them (they are cleared first). While that account still has an emergency or an
    /// undelivered cancel or all-clear here, its details and work stay untouched and nothing syncs: each call
    /// goes out only as that account, so it waits for it to sign in again, and the other account is not
    /// shown as signed in over them.
    private func sessionChanged(_ state: AuthState) {
        guard state != session else { return }
        guard case .signedIn(let user) = state else {
            session = state
            return
        }
        let unfinished = data.emergencySnapshot.unfinished
            + EmergencySnapshot(current: emergency.state, outbox: emergency.outbox).unfinished
        switch data.signIn(as: user.id, unfinished: unfinished) {
        case .hold:
            log.notice("Another account signed in while this phone holds an emergency that is not theirs.")
            session = .signedOut
            return
        case .replace:
            clearAccountData()
        case .adopt:
            break
        }
        if data.account != user.id {
            data.account = user.id
            Task { await save() }
        }
        session = state
        env.push.register()
        scheduleSync(after: .zero)
    }

    // MARK: - Notifications

    /// Acts on a notification only after checking its ids against what this phone knows.
    func handle(_ action: NotificationAction) {
        switch action {
        case .imOK(let eventID):
            emergency.imOK(eventID: eventID)
        case .openEmergency:
            break // The emergency layer covers the app whenever an emergency is active.
        case .incoming(let ownerUID, let emergencyID):
            Task { [weak self] in
                guard let self, var alert = await env.push.incomingAlert(ownerUID: ownerUID, emergencyID: emergencyID)
                else { return }
                // A second push for the same alert keeps what is already on screen.
                if incomingAlert?.id == alert.id { alert.medical = incomingAlert?.medical }
                let isNew = incomingAlert?.id != alert.id
                incomingAlert = alert
                if isNew { watchIncoming(alert, ownerUID: ownerUID, emergencyID: emergencyID) }
                // Never in front of the alert: shown only if that alert is still the one on screen.
                guard alert.medical == nil,
                      let medical = await env.push.incomingMedical(ownerUID: ownerUID, emergencyID: emergencyID),
                      incomingAlert?.id == alert.id, incomingAlert?.isResolved == false else { return }
                incomingAlert?.medical = medical
            }
        }
    }

    /// While an incoming alert is open: once its sender is safe the screen says so and their medical details
    /// go, since they were shared for as long as they needed help. Stops when the alert is closed or replaced.
    private func watchIncoming(_ alert: IncomingAlert, ownerUID: String, emergencyID: String) {
        let resolved = env.push.incomingResolved(ownerUID: ownerUID, emergencyID: emergencyID)
        incomingWatch = Task { [weak self] in
            for await _ in resolved {
                guard let self, !Task.isCancelled, incomingAlert?.id == alert.id else { return }
                incomingAlert?.medical = nil
                incomingAlert?.isResolved = true
            }
        }
    }

    // MARK: - Cloud sync

    /// Sync runs beside the app, never in front of it: the emergency flow reads only the phone's copy.
    private func scheduleSync(after delay: Duration) {
        guard case .signedIn = session else { return }
        syncing?.cancel()
        syncing = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            await self?.sync()
        }
    }

    /// Downloads, reconciles (`CloudMerge`), uploads what the server lacks and keeps the result. A local
    /// edit meanwhile cancels this run and starts another, so it is never overwritten.
    private func sync() async {
        guard case .signedIn(let user) = session, data.account == user.id else { return }
        let local = data.cloudRecord
        do {
            let remote = try await env.cloud.download()
            guard !Task.isCancelled, session == .signedIn(user) else { return }
            let (record, upload) = CloudMerge.reconcile(local: local, remote: remote,
                                                        isFirstSync: data.syncedAccount != user.id,
                                                        hasLocalChanges: data.hasUnsyncedChanges)
            if upload { try await env.cloud.upload(record) }
            guard !Task.isCancelled, session == .signedIn(user), data.account == user.id,
                  data.cloudRecord == local else { return }
            data.cloudRecord = record
            data.syncedAccount = user.id
            data.hasUnsyncedChanges = false
            isBackedUp = true
            await save()
        } catch {
            log.error("Sync failed: \((error as NSError).code, privacy: .public)")
            isBackedUp = false
        }
    }

    // MARK: - Changing data

    /// Changes saved data and saves it. Contacts are renumbered from their order.
    func update(_ change: (inout AppSnapshot) -> Void) {
        let synced = data.cloudRecord
        change(&data)
        data.contacts = data.contacts.renumbered()
        if data.cloudRecord != synced {
            data.hasUnsyncedChanges = true
            scheduleSync(after: .seconds(2))
        }
        data.emergencySnapshot = EmergencySnapshot(current: emergency.state, outbox: emergency.outbox)
        applySettings()
        Task { await save() }
    }

    func completeOnboarding() { update { $0.hasSeenOnboarding = true } }
    func completeSetup() { update { $0.isSetupComplete = true } }
    func setProtection(_ isOn: Bool) { update { $0.settings.isProtectionOn = isOn } }

    /// Removes this device's push registration, ends the session and clears this person's details from the
    /// phone, so the next person to use it sees nothing of theirs.
    func signOut() async throws {
        try requireNoActiveEmergency()
        try await env.push.unregister()
        try await env.auth.signOut()
        clearAccountData()
    }

    /// The server deletes the account and everything stored with it (and the device's registration), then
    /// the phone forgets it too.
    func deleteAccount() async throws {
        try requireNoActiveEmergency()
        try await env.auth.deleteAccount()
        clearAccountData()
    }

    /// An active emergency or an undelivered "I'm OK" belongs to this account; ending the session would strand it.
    private func requireNoActiveEmergency() throws {
        if let message = activeEmergencyProblem { throw ServiceUnavailable(message: message) }
    }

    private var activeEmergencyProblem: String? {
        switch emergency.state {
        case .countdown, .alerting: "End the emergency first. Your circle is relying on this account."
        case .idle, .resolved:
            emergency.outbox.isEmpty
                ? nil : "RescueMate is still telling your circle you're safe. Try again once you're online."
        }
    }

    /// Not through `update`: nothing of this must reach the server as an edit.
    private func clearAccountData() {
        syncing?.cancel()
        syncing = nil
        incomingAlert = nil
        isBackedUp = true
        data = AppSnapshot(hasSeenOnboarding: true)
        data.emergencySnapshot = EmergencySnapshot(current: emergency.state, outbox: emergency.outbox)
        applySettings()
        Task { await save() }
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
