import Foundation
import Observation
import os
import RescueMateCore

/// One thing that stops RescueMate from working fully, with what fixes it.
struct ReadinessItem: Identifiable, Equatable {
    /// Approximate location is a `.location` item (it applies only once location is allowed), a failed
    /// backup an `.offline` one (shown only while online), an unusable saved number a `.noContacts` one (only
    /// with a circle), a failed push registration a `.notifications` one (only with notifications allowed)
    /// and a stopped motion sensor a `.motion` one, so each kind appears at most once.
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
    /// Closed from the start of a sign-out or deletion until the auth stream says signed-out.
    @ObservationIgnored private var signOutGuard = SignOutGuard()
    /// The account the hold last turned away (`AppSnapshot.SignIn.hold`), while this phone's emergency waits
    /// for its own account. Cleared once that account or nobody is signed in.
    private(set) var heldOut: AuthUser?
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
    private(set) var pushRegistration: PushRegistration = .idle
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
        } else if let contact = data.contacts.unalertable.first {
            // The backend alerts the rest of the circle but sends nothing to a number it can't use.
            items.append(ReadinessItem(id: .noContacts, title: "Fix \(contact.name)'s number",
                                       detail: "They won't be called or texted until it's a full personal number.",
                                       fix: .addContact))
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
        } else if case .signedIn = session, pushRegistration == .failed {
            items.append(ReadinessItem(id: .notifications, title: "Alerts can't reach this iPhone",
                                       detail: "If someone who added you needs help, you won't be notified here. "
                                           + "RescueMate tries again when you're online or open it.",
                                       fix: nil))
        }
        if data.settings.isFallDetectionOn {
            if !env.motion.isAvailable {
                items.append(ReadinessItem(id: .motion, title: "Fall detection can't run",
                                           detail: "Motion sensing isn't available on this device.", fix: nil))
            } else if let item = permissionItem(.motion, id: .motion, title: "Fall detection is off",
                                                detail: "Allow Motion & Fitness so a fall can be noticed.") {
                items.append(item)
            } else if emergency.isMotionFailing {
                items.append(ReadinessItem(id: .motion, title: "Fall detection stopped",
                                           detail: "This iPhone stopped reading its motion sensor. RescueMate "
                                               + "tries again each time you open it.", fix: nil))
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
        case (.connected, .ready) where emergency.isHeartRateLost:
            items.append(ReadinessItem(id: .sensor, title: "Heart rate isn't being watched",
                                       detail: "Your sensor is connected but stopped sending readings. Check that "
                                           + "it's on and touching your skin.", fix: nil))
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

    /// What the emergency screens say while the emergency on them waits for its account to sign in again
    /// (`EmergencySnapshot.waitsForAccount`): a lost session, or another account held off. `nil` otherwise.
    var accountNotice: AccountNotice? {
        guard session != .unknown else { return nil }
        var signedIn: String?
        if case .signedIn(let user) = session { signedIn = user.id }
        guard EmergencySnapshot(current: emergency.state, outbox: emergency.outbox)
            .waitsForAccount(holder: data.account, signedIn: signedIn) else { return nil }
        return AccountNotice(heldOut: heldOut, ownerName: data.user?.name)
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
        retryPushRegistration()
    }

    /// A registration that ran out of retries starts over on returning to the app and to the network.
    private func retryPushRegistration() {
        guard case .signedIn = session, pushRegistration == .failed else { return }
        env.push.register()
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
        let registration = env.push.registration()
        subscriptions = [
            Task { [weak self] in for await state in auth { self?.sessionChanged(state) } },
            Task { [weak self] in
                for await value in online {
                    guard let self else { return }
                    if value && !isOnline {
                        emergency.connectivityRestored()
                        if !isBackedUp || data.hasUnsyncedChanges { scheduleSync(after: .seconds(1)) }
                        retryPushRegistration()
                    }
                    isOnline = value
                }
            },
            Task { [weak self] in for await value in connection { self?.sensor = value } },
            Task { [weak self] in for await value in radio { self?.bluetooth = value } },
            Task { [weak self] in for await value in precise { self?.isLocationPrecise = value } },
            Task { [weak self] in for await value in registration { self?.pushRegistration = value } },
        ]
    }

    /// A newly signed-in account registers this device and syncs. Decided before the session is installed:
    /// the details on this phone are bound to their account at sign-in, synced or not, and a different
    /// account never sees them (they are cleared first). While that account still has an emergency or an
    /// undelivered cancel or all-clear here, its details and work stay untouched and nothing syncs: each call
    /// goes out only as that account, so it waits for it to sign in again, and the other account is not
    /// shown as signed in over them.
    private func sessionChanged(_ state: AuthState) {
        // The held-off account signing out leaves the session as it was (signed out), but not who was held off.
        if state == .signedOut {
            heldOut = nil
            signOutGuard.authReportedSignedOut()
        }
        // A sign-in the stream queued before a sign-out or deletion, handled after it: never adopted, so the
        // account's backup is not synced back onto the emptied phone (`SignOutGuard`).
        if case .signedIn = state, !signOutGuard.admitsSignIn {
            return log.notice("Ignored a sign-in from before the sign-out.")
        }
        guard state != session else { return }
        // Automatic triggers follow who is signed in (`triggersAutomatically`).
        defer { applySettings() }
        guard case .signedIn(let user) = state else {
            session = state
            // A phone emptied by a sign-out is nobody's, even after a sign-in queued before it was handled.
            if state == .signedOut, data.account != nil {
                data.signedOut(unfinished: unfinished)
                if data.account == nil { Task { await save() } }
            }
            return
        }
        switch data.signIn(as: user.id, unfinished: unfinished) {
        case .hold:
            log.notice("Another account signed in while this phone holds an emergency that is not theirs.")
            heldOut = user
            session = .signedOut
            return
        case .replace:
            clearAccountData()
        case .adopt:
            break
        }
        heldOut = nil
        if data.account != user.id {
            data.account = user.id
            Task { await save() }
        }
        session = state
        env.push.register()
        scheduleSync(after: .zero)
    }

    /// The emergencies that still have something to send, saved or running.
    private var unfinished: [EmergencyEvent] {
        data.emergencySnapshot.unfinished + EmergencySnapshot(current: emergency.state, outbox: emergency.outbox).unfinished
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
            // A second push for the alert already on screen changes nothing: its watch is following it.
            guard incomingAlert?.id != emergencyID || incomingAlert?.ownerUID != ownerUID else { return }
            Task { [weak self] in
                guard let self, let alert = await env.push.incomingAlert(ownerUID: ownerUID, emergencyID: emergencyID),
                      incomingAlert?.id != alert.id else { return }
                incomingAlert = alert
                watchIncoming(alert)
                // Never in front of the alert, and kept only while that alert is still the one on screen. The
                // alert itself decides whether it may be shown (`IncomingAlert.medical`).
                guard let medical = await env.push.incomingMedical(ownerUID: ownerUID, emergencyID: emergencyID),
                      incomingAlert?.id == alert.id else { return }
                incomingAlert?.medical = medical
            }
        }
    }

    /// While an incoming alert is open it follows the server: the sender's status and location, and whether
    /// what is shown is still confirmed. Once they are safe, or the alert can no longer be read, their medical
    /// details go. Stops when the alert is closed or replaced.
    private func watchIncoming(_ alert: IncomingAlert) {
        let updates = env.push.incomingUpdates(ownerUID: alert.ownerUID, emergencyID: alert.id)
        incomingWatch = Task { [weak self] in
            for await event in updates {
                guard let self, !Task.isCancelled, incomingAlert?.id == alert.id else { return }
                incomingAlert?.apply(event)
            }
            // Ended without being cancelled: nothing follows the alert any more, so nothing on it is live.
            guard let self, !Task.isCancelled, incomingAlert?.id == alert.id else { return }
            incomingAlert?.apply(.lost)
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
        let generation = signOutGuard.generation
        let local = data.cloudRecord
        do {
            let remote = try await env.cloud.download(for: user.id)
            guard !Task.isCancelled, session == .signedIn(user), signOutGuard.mayApplySync(startedAt: generation)
            else { return }
            let (record, upload) = CloudMerge.reconcile(local: local, remote: remote,
                                                        isFirstSync: data.syncedAccount != user.id,
                                                        hasLocalChanges: data.hasUnsyncedChanges)
            if upload { try await env.cloud.upload(record, for: user.id) }
            guard !Task.isCancelled, session == .signedIn(user), data.account == user.id,
                  signOutGuard.mayApplySync(startedAt: generation), data.cloudRecord == local else { return }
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
        signOutGuard.begin()
        do {
            try await env.push.unregister()
            try await env.auth.signOut()
        } catch {
            signOutGuard.failed()
            throw error
        }
        await leave()
    }

    /// The server deletes the account and everything stored with it (and the device's registration), then
    /// the phone forgets it too.
    func deleteAccount() async throws {
        try requireNoActiveEmergency()
        signOutGuard.begin()
        do {
            try await env.auth.deleteAccount()
        } catch {
            signOutGuard.failed()
            throw error
        }
        await leave()
    }

    /// The session has ended: the account's work here stops (sync, the incoming alert and its watch), then its
    /// cloud cache and its saved details are erased. An erasure that fails is a storage problem on screen,
    /// never a cleanup claimed.
    private func leave() async {
        let sync = syncing
        let erased = clearAccountData()
        // Bounded: a Firestore call it is waiting on does not stop when cancelled.
        _ = try? await withTimeout(5) { await sync?.value }
        do {
            try await env.auth.clearCloudCache()
        } catch {
            storageProblem = Self.notErased
        }
        await erased.value
    }

    private static let notErased = "Some of your details couldn't be erased from this iPhone. Delete RescueMate to remove them."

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

    /// The account leaves this phone: automatic triggers stop at once, the incoming alert and its watch go,
    /// the paired sensor is forgotten (the next account must not be alerted from this person's heart rate),
    /// and the store is erased, set-aside copies included, before the fresh details are written. Not through
    /// `update`: nothing of this must reach the server as an edit. Done when the returned task is.
    @discardableResult
    private func clearAccountData() -> Task<Void, Never> {
        syncing?.cancel()
        syncing = nil
        signOutGuard.cleared()
        incomingAlert = nil
        isBackedUp = true
        data = AppSnapshot(hasSeenOnboarding: true)
        data.emergencySnapshot = EmergencySnapshot(current: emergency.state, outbox: emergency.outbox)
        applySettings()
        let erased = enqueueSave(erasingFirst: true)
        return Task { [heartRate = env.heartRate] in
            await heartRate.forget()
            await erased.value
        }
    }

    private func applySettings() {
        var signedIn: String?
        if case .signedIn(let user) = session { signedIn = user.id }
        emergency.monitor(protection: isLoaded && data.triggersAutomatically(signedIn: signedIn),
                          fallDetection: data.settings.isFallDetectionOn)
    }

    private func save() async { await enqueueSave().value }

    /// Saves in order: each save waits for the one before it. `erasingFirst` removes everything the store
    /// holds before writing; if that fails the screen says so rather than letting the erasure pass as done.
    private func enqueueSave(erasingFirst: Bool = false) -> Task<Void, Never> {
        let snapshot = data
        let previous = saving
        let task = Task { [weak self, store = env.store] in
            await previous?.value
            if erasingFirst {
                do { try await store.erase() } catch { self?.storageProblem = Self.notErased }
            }
            do {
                try await store.save(snapshot)
            } catch {
                self?.storageProblem = "Your latest changes couldn't be saved on this phone."
            }
        }
        saving = task
        return task
    }
}
