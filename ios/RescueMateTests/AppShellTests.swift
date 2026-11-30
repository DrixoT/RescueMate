import Foundation
import Testing
import RescueMateCore
@testable import RescueMate

@MainActor
@Suite struct Launch {
    @Test func noArgumentsIsLive() {
        let options = LaunchOptions(arguments: ["RescueMate"])
        #expect(!options.isDemo)
        #expect(options.screen == nil)
    }

    @Test func screenImpliesDemoInDebug() {
        let options = LaunchOptions(arguments: ["RescueMate", "-screen", "guard-attention"])
        #expect(options.isDemo)
        #expect(options.screen == .guardAttention)
    }

    @Test func unknownScreenIsIgnored() {
        #expect(LaunchOptions(arguments: ["RescueMate", "-screen", "nowhere"]).screen == nil)
        #expect(LaunchOptions(arguments: ["RescueMate", "-screen"]).screen == nil)
    }

    @Test func everyScreenHasAName() {
        #expect(DemoScreen.allCases.map(\.rawValue) == [
            "onboarding", "signin", "setup", "guard", "guard-paused", "guard-attention", "countdown", "alerting",
            "incoming", "incoming-safe", "circle", "assist", "you", "location", "gallery",
        ])
    }
}

@MainActor
@Suite struct Readiness {
    @Test func attentionShowsWhatIsMissingWithItsFix() async {
        let model = AppModel(env: .preview(attention: true))
        await model.start()
        let fixes = Dictionary(uniqueKeysWithValues: model.readiness.map { ($0.id, $0.fix) })
        #expect(fixes[.location] == .openSettings)
        #expect(fixes[.notifications] == .openSettings)
        #expect(fixes[.noContacts] == nil, "the persona has a circle")
    }

    @Test func neverHavingPairedASensorIsNotAProblem() async {
        let model = AppModel(env: .preview(attention: true))
        await model.start()
        #expect(model.sensor == .none)
        #expect(!model.readiness.contains { $0.id == .sensor })
    }

    @Test func aPairedSensorThatDroppedIsAProblem() async {
        var env = AppEnvironment.preview()
        env.heartRate = FixedHeartRate(state: .lost(PreviewHeartRate.sensor), radioState: .ready)
        let model = AppModel(env: env)
        await model.start()
        #expect(await eventually { model.readiness.contains { $0.id == .sensor && $0.fix == .connectSensor } })
    }

    @Test func bluetoothOffWithAPairedSensorIsAProblem() async {
        var env = AppEnvironment.preview()
        env.heartRate = FixedHeartRate(state: .lost(PreviewHeartRate.sensor), radioState: .off)
        let model = AppModel(env: env)
        await model.start()
        #expect(await eventually { model.readiness.contains { $0.id == .sensor && $0.title == "Bluetooth is off" } })
    }

    @Test func aFreshInstallAsksForACircle() async {
        var env = AppEnvironment.preview()
        env.initialSnapshot = AppSnapshot(hasSeenOnboarding: true)
        let model = AppModel(env: env)
        await model.start()
        #expect(model.readiness.first?.id == .noContacts)
        #expect(model.readiness.first?.fix == .addContact)
    }
}

/// Waits up to a second for `condition`.
@MainActor private func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<100 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

/// A sensor that stays in one state.
private struct FixedHeartRate: HeartRateService {
    var state: SensorConnection
    var radioState: BluetoothRadio
    func scan() -> AsyncStream<[HeartRateSensor]> { AsyncStream { $0.finish() } }
    func connect(_ sensor: HeartRateSensor) async throws {}
    func forget() async {}
    func connection() -> AsyncStream<SensorConnection> { AsyncStream { $0.yield(state) } }
    func radio() -> AsyncStream<BluetoothRadio> { AsyncStream { $0.yield(radioState) } }
    func heartRates() -> AsyncStream<HeartRateSample?> { AsyncStream { $0.finish() } }
}

/// The backend is unreachable: every call fails and can be retried.
private struct OfflineDispatcher: AlertDispatcher {
    struct Offline: Error {}
    func arm(_ request: ArmRequest, senderName: String, circle: [EmergencyContact],
             medical: MedicalProfile?) async throws -> EmergencyReply {
        throw Offline()
    }
    func cancel(eventID: String, owner: String?) async throws -> EmergencyReply { throw Offline() }
    func alertNow(eventID: String, owner: String?) async throws -> EmergencyReply { throw Offline() }
    func updateLocation(eventID: String, owner: String?, _ location: Coordinate) async throws { throw Offline() }
    func resolve(eventID: String, owner: String?, outcome: EmergencyOutcome) async throws -> EmergencyReply {
        throw Offline()
    }
    func status(eventID: String, owner: String?, circle: [EmergencyContact]) -> AsyncStream<EmergencyProgress.Update> {
        AsyncStream { _ in }
    }
}

@MainActor
@Suite struct Coordinator {

    @Test func aCountdownSavedBeforeADeadlineThatHasPassedRestoresAsAlerting() async {
        var env = AppEnvironment.preview()
        let event = EmergencyEvent(id: "e1", kind: .fallDetected, triggeredAt: .now.addingTimeInterval(-600), location: nil)
        env.initialSnapshot.emergency = .countdown(event, deadline: event.triggeredAt.addingTimeInterval(60), remote: .confirmed)
        let model = AppModel(env: env)
        await model.start()
        #expect(await eventually {
            if case .alerting(let restored, _, _, _) = model.emergency.state { restored.id == "e1" } else { false }
        })
    }

    @Test func imOKDuringTheCountdownCancelsAndIsKeptInHistory() async {
        let model = AppModel(env: .preview())
        await model.start()
        model.emergency.triggerSOS()
        #expect(await eventually { if case .countdown = model.emergency.state { true } else { false } })
        model.emergency.imOK()
        #expect(await eventually {
            if case .resolved(_, .cancelled, _, .confirmed) = model.emergency.state { true } else { false }
        })
        #expect(model.data.history.first?.outcome == .cancelled)
        model.emergency.dismiss()
        #expect(await eventually { model.emergency.state.isIdle })
    }
}

@MainActor
@Suite struct Truthful {
    @Test func theArmedLocationIsSharedAndClearedWhenTheEmergencyEnds() async {
        let model = AppModel(env: .preview())
        await model.start()
        #expect(model.location != nil)
        model.emergency.triggerSOS()
        #expect(await eventually { model.emergency.lastSharedLocation != nil })
        #expect(model.emergency.lastSharedLocation?.eventID == model.emergency.state.event?.id)
        // The newest acknowledged fix may already be a tracking update rather than the one sent with the
        // arm, so compare the place, not the whole sample (its timestamp differs).
        #expect(model.emergency.lastSharedLocation?.coordinate.latitude == model.emergency.state.event?.location?.latitude)
        #expect(model.emergency.lastSharedLocation?.coordinate.longitude == model.emergency.state.event?.location?.longitude)
        model.emergency.imOK()
        #expect(await eventually { model.emergency.state.resolutionDelivery == .delivered })
        #expect(model.emergency.lastSharedLocation == nil)
    }

    @Test func anUnacknowledgedLocationIsNeverShared() async {
        var env = AppEnvironment.preview()
        env.alerts = OfflineDispatcher()
        let model = AppModel(env: env)
        await model.start()
        model.emergency.triggerSOS()
        #expect(await eventually {
            if case .countdown(_, _, .failing) = model.emergency.state { true } else { false }
        })
        #expect(model.emergency.lastSharedLocation == nil)
    }

    @Test func aCancelThatCannotBeDeliveredSaysItIsBeingRetried() async {
        var env = AppEnvironment.preview()
        env.alerts = OfflineDispatcher()
        let model = AppModel(env: env)
        await model.start()
        model.emergency.triggerSOS()
        #expect(await eventually { if case .countdown = model.emergency.state { true } else { false } })
        model.emergency.imOK()
        #expect(await eventually { model.emergency.state.resolutionDelivery == .retrying(attempts: 1) })
        #expect(model.emergency.outbox.map(\.delivery) == [.retrying(attempts: 1)])
    }

    @Test func theNotificationsImOKCancelsOnlyItsOwnRunningCountdown() async {
        let model = AppModel(env: .preview())
        await model.start()
        model.emergency.triggerSOS()
        #expect(await eventually { if case .countdown = model.emergency.state { true } else { false } })
        let id = model.emergency.state.event?.id ?? ""
        model.handle(.imOK(eventID: "another"))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(model.emergency.state.resolutionDelivery == nil)
        model.handle(.imOK(eventID: id))
        #expect(await eventually {
            if case .resolved(_, .cancelled, _, _) = model.emergency.state { true } else { false }
        })
    }

    @Test func noNotificationActionMarksThemSafeOnceAlerting() async {
        let model = AppModel(env: .preview())
        await model.start()
        model.emergency.triggerSOS()
        #expect(await eventually { if case .countdown = model.emergency.state { true } else { false } })
        model.emergency.alertNow()
        #expect(await eventually { if case .alerting = model.emergency.state { true } else { false } })
        model.handle(.imOK(eventID: model.emergency.state.event?.id ?? ""))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(await eventually { if case .alerting = model.emergency.state { true } else { false } })
    }

    @Test func onlineSpeechLeavesThePhoneAndOnDeviceSpeechDoesNot() {
        #expect(AssistantMode.onDevice.speechDestination == .staysOnDevice)
        #expect(AssistantMode.online.speechDestination == .voiceProvider(name: "ElevenLabs"))
    }
}

/// An auth stream the test drives, as Firebase's listener would.
private final class ScriptedAuth: AuthService {
    let state = Broadcast<AuthState>(.signedIn(PreviewPersona.authUser))
    func states() -> AsyncStream<AuthState> { state.stream() }
    func signInWithApple() async throws {}
    func signInWithGoogle() async throws {}
    func signIn(email: String, password: String) async throws {}
    func signUp(email: String, password: String) async throws {}
    func sendPasswordReset(email: String) async throws {}
    func signOut() async throws { state.send(.signedOut) }
    func deleteAccount() async throws { state.send(.signedOut) }
    func clearCloudCache() async throws {}
}

@MainActor
@Suite struct AccountSwitch {
    @Test func anotherAccountSigningInOverAnEmergencyLeavesItAndItsDetailsWithItsOwnAccount() async {
        var env = AppEnvironment.preview()
        let auth = ScriptedAuth()
        env.auth = auth
        env.alerts = OfflineDispatcher()
        let model = AppModel(env: env)
        await model.start()
        let owner = PreviewPersona.authUser.id
        #expect(await eventually { model.data.account == owner })
        let contacts = model.data.contacts
        model.emergency.triggerSOS()
        #expect(await eventually { model.emergency.state.event?.ownerUID == owner })

        auth.state.send(.signedIn(AuthUser(id: "someone-else", email: nil, name: nil)))
        #expect(await eventually { model.session == .signedOut })
        #expect(model.data.account == owner)
        #expect(model.data.contacts == contacts)
        #expect(model.emergency.state.event?.ownerUID == owner)

        auth.state.send(.signedIn(PreviewPersona.authUser))
        #expect(await eventually { model.session == .signedIn(PreviewPersona.authUser) })
        #expect(model.data.contacts == contacts)
    }
}

/// Motion the test drives: it counts who is listening, so a test sees fall detection start and stop, and it
/// delivers samples and failures on demand.
private final class ControlledMotion: MotionService {
    private(set) var listening = 0
    private var listeners: [AsyncStream<AccelerationSample>.Continuation] = []
    let failed = Broadcast<Void>(replaysLatest: false)
    var isAvailable: Bool { true }
    func accelerations() -> AsyncStream<AccelerationSample> {
        listening += 1
        let (stream, continuation) = AsyncStream.makeStream(of: AccelerationSample.self)
        listeners.append(continuation)
        continuation.onTermination = { _ in Task { @MainActor in self.listening -= 1 } }
        return stream
    }
    func failures() -> AsyncStream<Void> { failed.stream() }
    /// A phone lying still.
    func deliver() {
        for listener in listeners { listener.yield(AccelerationSample(x: 0, y: 0, z: 9.80665, time: 1)) }
    }
}

/// A sensor that stays paired until it is forgotten, sending the readings the test gives it.
private final class PairedHeartRate: HeartRateService {
    let state = Broadcast<SensorConnection>(.connected(PreviewHeartRate.sensor))
    let readings = Broadcast<HeartRateSample?>(replaysLatest: false)
    private(set) var forgotten = 0
    func scan() -> AsyncStream<[HeartRateSensor]> { AsyncStream { $0.finish() } }
    func connect(_ sensor: HeartRateSensor) async throws { state.send(.connected(sensor)) }
    func forget() async {
        forgotten += 1
        state.send(.none)
    }
    func connection() -> AsyncStream<SensorConnection> { state.stream() }
    func radio() -> AsyncStream<BluetoothRadio> { AsyncStream { $0.yield(.ready) } }
    func heartRates() -> AsyncStream<HeartRateSample?> { readings.stream() }
}

/// Registration the test decides the outcome of.
private final class ControlledPush: CloudPush {
    let state = Broadcast<PushRegistration>(.idle)
    private(set) var registrations = 0
    func register() {
        registrations += 1
        state.send(.registering)
    }
    func apnsRegistrationFailed() { state.send(.failed) }
    func registration() -> AsyncStream<PushRegistration> { state.stream() }
    func unregister() async throws { state.send(.idle) }
    func incomingAlert(ownerUID: String, emergencyID: String) async -> IncomingAlert? { nil }
    func incomingMedical(ownerUID: String, emergencyID: String) async -> IncomingMedical? { nil }
    func incomingUpdates(ownerUID: String, emergencyID: String) -> AsyncStream<IncomingWatchEvent> {
        AsyncStream { $0.finish() }
    }
}

private final class ControlledConnectivity: Connectivity {
    let online = Broadcast<Bool>(true)
    func isOnline() -> AsyncStream<Bool> { online.stream() }
}

/// Allowed, but the countdown's notification can never be scheduled.
private struct UnschedulableNotifications: NotificationService {
    struct Failed: Error {}
    func access() async -> NotificationAccess { .allowed }
    func requestAccess() async -> NotificationAccess { .allowed }
    func scheduleDeadline(at date: Date, eventID: String) async throws { throw Failed() }
    func showAlerting(eventID: String) async {}
    func cancelEmergencyNotifications(eventID: String) async {}
    func pushTokens() -> AsyncStream<String> { AsyncStream { $0.finish() } }
}

@MainActor
@Suite struct RuntimeReadiness {
    @Test func motionFailureRemovesProtectedReadiness() async {
        var env = AppEnvironment.preview()
        let motion = ControlledMotion()
        env.motion = motion
        let model = AppModel(env: env)
        await model.start()
        #expect(await eventually { motion.listening == 1 })
        #expect(!model.readiness.contains { $0.id == .motion })

        motion.failed.send(())
        #expect(await eventually { model.readiness.contains { $0.id == .motion && $0.title == "Fall detection stopped" } })
        #expect(model.needsAttention)

        motion.deliver()
        #expect(await eventually { !model.readiness.contains { $0.id == .motion } })
    }

    @Test func pushRegistrationExhaustionIsVisibleAndRetriesOnRecovery() async {
        var env = AppEnvironment.preview()
        let push = ControlledPush()
        let network = ControlledConnectivity()
        env.push = push
        env.connectivity = network
        let model = AppModel(env: env)
        await model.start()
        #expect(await eventually { push.registrations == 1 })

        push.state.send(.failed)
        #expect(await eventually { model.readiness.contains { $0.id == .notifications && $0.fix == nil } })

        network.online.send(false)
        #expect(await eventually { !model.isOnline })
        network.online.send(true)
        #expect(await eventually { push.registrations == 2 })
        #expect(await eventually { !model.readiness.contains { $0.id == .notifications } })

        push.state.send(.failed)
        #expect(await eventually { model.readiness.contains { $0.id == .notifications } })
        await model.sceneBecameActive()
        #expect(push.registrations == 3)
    }

    @Test func deadlineNotificationFailureIsShownDuringCountdown() async {
        var env = AppEnvironment.preview()
        env.notifications = UnschedulableNotifications()
        let model = AppModel(env: env)
        await model.start()
        model.emergency.triggerSOS()
        #expect(await eventually { if case .countdown = model.emergency.state { true } else { false } })
        #expect(await eventually { model.emergency.isDeadlineNotificationMissing })
        model.emergency.imOK()
        #expect(await eventually { !model.emergency.isDeadlineNotificationMissing })
    }

    @Test func aSavedNumberTheBackendWouldRefuseIsNamed() async {
        var env = AppEnvironment.preview()
        env.cloud = UnavailableCloudSync() // A restore must not replace the circle under test.
        env.initialSnapshot.contacts.append(
            EmergencyContact(id: "bad", name: "Robin", phone: "+1234567", relationship: "Friend"))
        let model = AppModel(env: env)
        await model.start()
        let item = model.readiness.first { $0.id == .noContacts }
        #expect(item?.title == "Fix Robin's number")
        #expect(item?.fix == .addContact)
    }

    @Test func connectedSensorSilenceExpiresReadingAndRemovesLiveClaim() async {
        var env = AppEnvironment.preview()
        let sensor = PairedHeartRate()
        env.heartRate = sensor
        let model = AppModel(env: env)
        await model.start()
        #expect(await eventually { model.sensor == .connected(PreviewHeartRate.sensor) })
        // Connected, no reading yet: nothing has gone quiet.
        #expect(!model.readiness.contains { $0.id == .sensor })

        sensor.readings.send(HeartRateSample(bpm: 70, at: .now))
        #expect(await eventually { model.emergency.heartRate?.bpm == 70 })
        sensor.readings.send(nil)
        #expect(await eventually { model.emergency.heartRate == nil })
        #expect(model.readiness.contains { $0.id == .sensor && $0.title == "Heart rate isn't being watched" })

        sensor.readings.send(HeartRateSample(bpm: 71, at: .now))
        #expect(await eventually { !model.readiness.contains { $0.id == .sensor } })
    }
}

@MainActor
@Suite struct LeavingThePhone {
    @Test func signOutStopsAutomaticTriggersAndNextAccountDoesNotInheritSensor() async throws {
        var env = AppEnvironment.preview()
        let auth = ScriptedAuth()
        let motion = ControlledMotion()
        let sensor = PairedHeartRate()
        env.auth = auth
        env.motion = motion
        env.heartRate = sensor
        let model = AppModel(env: env)
        await model.start()
        #expect(await eventually { model.phase == .main && motion.listening == 1 })
        #expect(await eventually { model.sensor == .connected(PreviewHeartRate.sensor) })

        try await model.signOut()
        #expect(await eventually { model.phase == .signIn })
        #expect(await eventually { motion.listening == 0 })
        #expect(sensor.forgotten == 1)

        auth.state.send(.signedIn(AuthUser(id: "someone-else", email: nil, name: nil)))
        #expect(await eventually { model.phase == .setup })
        #expect(model.sensor == .none)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(motion.listening == 0, "nobody's setup is complete, so nothing triggers")
    }

    @Test func accountDeletionErasesQuarantinedSnapshots() async throws {
        let env = AppEnvironment.preview()
        let folder = env.store.fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let aside = folder.appending(path: "rescuemate.unreadable-1.json")
        try Data("{\"user\":{\"name\":\"Alex\"}}".utf8).write(to: aside)
        let model = AppModel(env: env)
        await model.start()
        try await model.deleteAccount()
        #expect(!FileManager.default.fileExists(atPath: aside.path))
        #expect(try await env.store.load()?.user == nil)
        #expect(model.storageProblem == nil)
    }
}
