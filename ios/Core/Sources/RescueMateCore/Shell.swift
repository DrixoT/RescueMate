import Foundation

// Rules of the app shell that need no device, so they are tested here.

// MARK: - Incoming alert

/// What the watch on someone else's emergency document reports.
public enum IncomingWatchEvent: Equatable, Sendable {
    /// A read from the server that passed every check.
    case server(IncomingEmergency)
    /// Nothing current: the read came from this phone's cache, or the watch failed and is retrying.
    case unverified
    /// The emergency can no longer be read: the server refuses it, it is gone, or it fails a check.
    case lost
}

/// Someone else's emergency as the open alert screen shows it. It starts from a checked read
/// (`IncomingEmergency`) and follows the watch (`apply`), so it never says more than the server last confirmed.
public struct IncomingAlert: Identifiable, Equatable, Sendable {
    public var id: String
    /// The sender's account, verified by the server read. The call-back number comes from the contact linked
    /// to it, never from a name.
    public var ownerUID: String
    public var senderName: String
    public var kind: TriggerKind
    /// Where they were at the last checked read, with the fix's own time (`IncomingEmergency.location`).
    public var location: Coordinate?
    /// When their circle started being alerted, by the server's clock: the incident's time, however late the
    /// alert is opened.
    public var alertedAt: Date
    /// They marked themselves safe while this alert was open.
    public var isResolved: Bool
    /// The server confirmed what is shown and the watch is following it. `false` while the last read came
    /// from this phone's cache, while reconnecting, and once it can no longer be read.
    public private(set) var isLive: Bool
    /// The read was refused for good: nothing shared can be shown again.
    private var isLost = false
    private var shared: IncomingMedical?

    /// What they chose to share for this alert. Loaded after the alert is on screen, so it may arrive late.
    /// Shown only while the server confirms they still need help; dropped for good once they are safe or the
    /// alert can no longer be read, so a late read cannot bring it back.
    public var medical: IncomingMedical? {
        get { isLive && !isResolved ? shared : nil }
        set { shared = isLost || isResolved ? nil : newValue }
    }

    public init(id: String, ownerUID: String, senderName: String, kind: TriggerKind, location: Coordinate?,
                alertedAt: Date, medical: IncomingMedical? = nil, isResolved: Bool = false, isLive: Bool = true) {
        self.id = id
        self.ownerUID = ownerUID
        self.senderName = senderName
        self.kind = kind
        self.location = location
        self.alertedAt = alertedAt
        self.isResolved = isResolved
        self.isLive = isLive
        shared = isResolved ? nil : medical
    }

    /// `nil` unless they still need help (an alerting or failed emergency always has `alertingAt`).
    /// `isLive` is `false` for a read served from this phone's cache.
    public init?(_ emergency: IncomingEmergency, isLive: Bool) {
        guard emergency.needsHelp, let alertedAt = emergency.alertingAt else { return nil }
        self.init(id: emergency.id, ownerUID: emergency.ownerUID, senderName: emergency.senderName,
                  kind: emergency.kind, location: emergency.location, alertedAt: alertedAt, isLive: isLive)
    }

    public mutating func apply(_ event: IncomingWatchEvent) {
        switch event {
        case .server(let emergency):
            guard emergency.id == id, emergency.ownerUID == ownerUID, !isLost else { return }
            isLive = true
            if !emergency.needsHelp {
                isResolved = true
                shared = nil
            }
            location = emergency.location
        case .unverified:
            isLive = false
        case .lost:
            isLive = false
            isLost = true
            shared = nil
        }
    }
}

// MARK: - Account

extension EmergencySnapshot {
    /// The emergency on screen still has something to send and nobody is signed in as the account it goes out
    /// as (`EmergencyAccount`): the screen asks for that account's sign-in. Nothing to send (an empty circle, a
    /// delivered resolution) waits for nobody.
    public func waitsForAccount(holder: String?, signedIn uid: String?) -> Bool {
        guard let event = current.event, !current.hasNobodyToAlert, unfinished.contains(where: { $0.id == event.id })
        else { return false }
        return !EmergencyAccount.maySend(as: EmergencyAccount.sender(owner: event.ownerUID, holder: holder), signedIn: uid)
    }
}

// MARK: - Circle

extension [EmergencyContact] {
    /// Saved contacts whose number the alert backend refuses: it sends them nothing, so each is a readiness
    /// problem that names the person.
    public var unalertable: [EmergencyContact] {
        filter { (try? Validation.phone($0.phone)) == nil }
    }
}

// MARK: - Automatic triggers

extension AppSnapshot {
    /// Falls and heart rate start an emergency only for the signed-in account these details are bound to,
    /// once its setup is complete and protection is on: never over the sign-in screen, and never from the
    /// defaults a sign-out leaves (protection on, nobody's circle).
    public func triggersAutomatically(signedIn uid: String?) -> Bool {
        guard let uid, account == uid, hasSeenOnboarding, isSetupComplete else { return false }
        return settings.isProtectionOn
    }
}

// MARK: - Leaving the phone

/// Sign-out and account deletion, against the auth stream. The stream can still hold a `.signedIn` for the
/// leaving account, queued before the sign-out; handled after the clear it would adopt the emptied phone and
/// sync the account's backup straight back onto it. So once leaving has begun no sign-in is adopted until the
/// stream reports signed-out (or the leave failed and the person is still signed in), and a sync that started
/// before the clear (`generation`) is never applied.
public struct SignOutGuard: Equatable, Sendable {
    public private(set) var isLeaving = false
    /// Moves at every clear of the account's details.
    public private(set) var generation = 0

    public init() {}

    public var admitsSignIn: Bool { !isLeaving }

    public mutating func begin() { isLeaving = true }

    /// The details are cleared: anything a sync read before now belongs to the account that left.
    public mutating func cleared() { generation += 1 }

    /// Sign-out did not happen (unregistering or Firebase refused): they are still signed in.
    public mutating func failed() { isLeaving = false }

    public mutating func authReportedSignedOut() { isLeaving = false }

    public func mayApplySync(startedAt syncGeneration: Int) -> Bool { !isLeaving && syncGeneration == generation }
}
