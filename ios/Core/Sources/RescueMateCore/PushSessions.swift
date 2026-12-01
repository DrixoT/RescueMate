import Foundation

/// The registration sessions (`registerDevice`'s `session`) this install has used, kept across launches. A
/// session's registrations can still be running on the server after the app that sent them is gone, so a
/// session stays on record until signing out has written its signed-out marker
/// (`users/{uid}/signedOutSessions/{id}`), which makes the server refuse them.
public struct PushSessions: Codable, Equatable, Sendable {
    public struct Session: Codable, Equatable, Sendable {
        public var uid: String
        public var id: String

        public init(uid: String, id: String) {
            self.uid = uid
            self.id = id
        }
    }

    /// The session new registrations use.
    public private(set) var current: Session?
    /// Sessions whose sign-out started but whose marker is not known to be written.
    public private(set) var ending: [Session] = []

    public init() {}

    /// The session to register `uid` with: the current one if it is theirs (also after a relaunch), otherwise
    /// a new one from `newID`. Store the result before the request goes out.
    public mutating func session(for uid: String, newID: () -> String) -> Session {
        if let current, current.uid == uid { return current }
        // Another account's session may still have a registration running: it waits for that account's sign-out.
        if let current { ending.append(current) }
        let fresh = Session(uid: uid, id: newID())
        current = fresh
        return fresh
    }

    /// Signing `uid` out: from now on its current session is over, whether or not the marker write below gets an
    /// answer, so a registration resumed afterwards takes a new one instead of a session the server may already
    /// refuse. Returns every session of `uid` that still needs its marker.
    public mutating func beginSignOut(of uid: String) -> [Session] {
        if let current, current.uid == uid {
            ending.append(current)
            self.current = nil
        }
        // ponytail: kept until written; a list of a few entries per sign-out attempt, pruned when they succeed.
        return ending.filter { $0.uid == uid }
    }

    /// Its marker is written (or was already): nothing of that session can register any more.
    public mutating func ended(_ session: Session) {
        ending.removeAll { $0 == session }
    }

    /// The server refused `session` as already signed out while this account still wants to register: start a
    /// new one rather than retrying a session that can never succeed.
    @discardableResult
    public mutating func refusedAsEnded(_ session: Session, newID: () -> String) -> Session {
        guard current == session else { return current ?? session }
        let fresh = Session(uid: session.uid, id: newID())
        current = fresh
        return fresh
    }
}

/// Whether a push registration may start now. While an account is signing out, nothing may register it: a
/// registration started then (the network came back, the app came to the front) would carry a session that
/// sign-out has already passed over, so nothing would fence it and it could recreate the device record after
/// sign-out removed it. Not stored: a sign-out the app did not finish leaves the person signed in, and after a
/// relaunch they register as usual.
public struct RegistrationGate: Equatable, Sendable {
    /// The account being signed out, until sign-out fails or Firebase reports someone else or nobody.
    public private(set) var signingOut: String?

    public init() {}

    public mutating func beginSignOut(of uid: String) { signingOut = uid }

    /// Sign-out failed and they stay signed in: registering is allowed again (with a new session).
    public mutating func signOutFailed() { signingOut = nil }

    /// Firebase's signed-in account changed. After a successful sign-out the gate stays closed for that account
    /// until it really is signed out (or another one is signed in), so a retry in between registers nothing.
    public mutating func authChanged(to uid: String?) {
        if uid != signingOut { signingOut = nil }
    }

    public func allowsRegistration(of uid: String?) -> Bool {
        guard let uid else { return false }
        return uid != signingOut
    }
}
