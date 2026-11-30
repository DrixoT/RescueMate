import Foundation
import Testing
@testable import RescueMateCore

/// The app shell's rules that need no device: what an open incoming alert may show, and which saved contacts
/// the alert backend would refuse.
@Suite struct IncomingAlertRules {
    let id = "3f2504e0-4f89-41d3-9a0c-0305e82c3301"
    let created = Date(timeIntervalSince1970: 1_000)
    let alerting = Date(timeIntervalSince1970: 1_060)

    func read(_ changes: [String: Any] = [:]) -> IncomingEmergency {
        var fields: [String: Any] = [
            "id": id, "ownerUid": "owner", "linkedUids": ["me"], "status": "alerting", "trigger": "fall",
            "person": ["name": "Maya"], "location": ["latitude": 37.8, "longitude": -122.4, "accuracy": 9.0],
            "createdAt": created, "alertingAt": alerting, "updatedAt": alerting,
        ]
        for (key, value) in changes { fields[key] = value }
        return IncomingEmergency(ownerUID: "owner", id: id, fields: fields, viewerUID: "me")!
    }

    let medical = IncomingMedical(bloodType: "O+", allergies: ["Penicillin"])

    @Test func incomingAlertFollowsLocationAndPreservesOriginalIncidentAndFixAge() throws {
        // Opened hours later: the incident's time is the server's, not when the alert was opened.
        let armedFix = Date(timeIntervalSince1970: 1_001)
        var alert = try #require(IncomingAlert(read(["updatedAt": Date(timeIntervalSince1970: 9_000),
            "location": ["latitude": 37.8, "longitude": -122.4, "accuracy": 9.0, "at": armedFix]]), isLive: true))
        #expect(alert.alertedAt == alerting)
        // Each stored fix carries the server's time of accepting it.
        #expect(alert.location?.timestamp == armedFix)

        // They moved: the screen follows, with the fix's own time.
        let moved = Date(timeIntervalSince1970: 9_200)
        alert.apply(.server(read(["location": ["latitude": 37.81, "longitude": -122.41, "accuracy": 5.0, "at": moved],
                                  "updatedAt": moved])))
        #expect(alert.location == Coordinate(latitude: 37.81, longitude: -122.41, accuracy: 5, timestamp: moved))
        #expect(alert.alertedAt == alerting)
        #expect(alert.isLive)
    }

    /// sol 12: the rescuer saw L0, lost the connection; L1 was stored at t=100; a contact's response wrote the
    /// document at t=500. The reconnect delivers one coalesced snapshot: L1 with `updatedAt` 500. The fix is as
    /// old as L1, never as new as the unrelated write.
    @Test func aCoalescedSnapshotAfterAReconnectKeepsTheFixsOwnTime() throws {
        let l0 = ["latitude": 37.8, "longitude": -122.4, "accuracy": 9.0, "at": created] as [String: Any]
        var alert = try #require(IncomingAlert(read(["location": l0]), isLive: true))
        alert.apply(.unverified)
        let l1At = Date(timeIntervalSince1970: 1_100)
        alert.apply(.server(read(["location": ["latitude": 37.9, "longitude": -122.5, "accuracy": 6.0, "at": l1At],
                                  "updatedAt": Date(timeIntervalSince1970: 1_500)])))
        #expect(alert.location == Coordinate(latitude: 37.9, longitude: -122.5, accuracy: 6, timestamp: l1At))

        // An older server stores no time with the fix: it is dated by the emergency's creation, the earliest it
        // can have been stored, never by `updatedAt`.
        var older = try #require(IncomingAlert(read(), isLive: true))
        #expect(older.location?.timestamp == created)
        older.apply(.server(read(["location": ["latitude": 37.9, "longitude": -122.5, "accuracy": 6.0],
                                  "updatedAt": Date(timeIntervalSince1970: 1_500)])))
        #expect(older.location == Coordinate(latitude: 37.9, longitude: -122.5, accuracy: 6, timestamp: created))
    }

    @Test func incomingWatchFailureCannotLeaveMedicalIDPresentedAsCurrentlyShared() throws {
        var alert = try #require(IncomingAlert(read(), isLive: true))
        alert.medical = medical
        #expect(alert.medical == medical)

        // Offline, or reconnecting after an error: nothing on screen is current, so the details are not shown
        // as shared now, and the alert stops claiming to be live.
        alert.apply(.unverified)
        #expect(!alert.isLive)
        #expect(alert.medical == nil)
        // The server confirms it again: still alerting, still shared.
        alert.apply(.server(read()))
        #expect(alert.isLive)
        #expect(alert.medical == medical)

        // The read is refused for good (or the document is gone): the details go and cannot come back, even
        // from a medical read that was already on its way.
        alert.apply(.lost)
        #expect(!alert.isLive)
        #expect(alert.medical == nil)
        alert.medical = medical
        #expect(alert.medical == nil)
        alert.apply(.server(read()))
        #expect(alert.medical == nil)
    }

    @Test func resolutionEndsTheSharingForGood() throws {
        var alert = try #require(IncomingAlert(read(), isLive: true))
        alert.medical = medical
        alert.apply(.server(read(["status": "resolved"])))
        #expect(alert.isResolved)
        #expect(alert.medical == nil)
        alert.medical = medical
        #expect(alert.medical == nil)
    }

    @Test func aCachedFirstReadIsNotLiveAndShowsNoMedicalID() throws {
        var alert = try #require(IncomingAlert(read(), isLive: false))
        alert.medical = medical
        #expect(alert.medical == nil)
        alert.apply(.server(read()))
        #expect(alert.medical == medical)
    }

    @Test func anotherEmergencysReadIsIgnored() throws {
        var alert = try #require(IncomingAlert(read(), isLive: true))
        let other = try #require(IncomingEmergency(
            ownerUID: "owner", id: "3f2504e0-4f89-41d3-9a0c-0305e82c3302",
            fields: ["id": "3f2504e0-4f89-41d3-9a0c-0305e82c3302", "ownerUid": "owner", "linkedUids": ["me"],
                     "status": "resolved", "trigger": "sos", "person": ["name": "Maya"]],
            viewerUID: "me"))
        alert.apply(.server(other))
        #expect(!alert.isResolved)
    }

    @Test func onlyAnAlertThatNeedsHelpOpens() {
        #expect(IncomingAlert(read(["status": "resolved"]), isLive: true) == nil)
        #expect(IncomingAlert(read(["status": "failed"]), isLive: true) != nil)
    }
}

@Suite struct CircleReadiness {
    @Test func savedContactsTheBackendWouldRefuseAreNamed() {
        let circle = [
            EmergencyContact(id: "a", name: "Maya", phone: "+14155550101", relationship: "Sister"),
            EmergencyContact(id: "b", name: "Sam", phone: "+1234567", relationship: "Friend"),
            EmergencyContact(id: "c", name: "Toll", phone: "+18005550100", relationship: "Work"),
            EmergencyContact(id: "d", name: "Ana", phone: "+447700900123", relationship: "Friend"),
        ]
        #expect(circle.unalertable.map(\.id) == ["b", "c"])
    }
}

@Suite struct AutomaticTriggers {
    var owned: AppSnapshot {
        var data = AppSnapshot(hasSeenOnboarding: true, isSetupComplete: true)
        data.account = "alex"
        return data
    }

    @Test func runOnlyForTheSignedInOwnerOnceSetUp() {
        #expect(owned.triggersAutomatically(signedIn: "alex"))
        // Signed out, or someone else signed in: never over the sign-in screen.
        #expect(!owned.triggersAutomatically(signedIn: nil))
        #expect(!owned.triggersAutomatically(signedIn: "sam"))
        // The fresh details a sign-out leaves have protection on by default and nobody's setup.
        #expect(!AppSnapshot(hasSeenOnboarding: true).triggersAutomatically(signedIn: "alex"))
        var paused = owned
        paused.settings.isProtectionOn = false
        #expect(!paused.triggersAutomatically(signedIn: "alex"))
        var unfinished = owned
        unfinished.isSetupComplete = false
        #expect(!unfinished.triggersAutomatically(signedIn: "alex"))
    }
}

/// A phone that holds nothing of an account is nobody's: a sign-in event queued before a sign-out and handled
/// after it must not leave the emptied phone bound to that account.
@Suite struct SignedOutBinding {
    @Test func aStaleSignInAfterSignOutLeavesTheEmptyPhoneNobodys() {
        var data = AppSnapshot(hasSeenOnboarding: true) // What a sign-out leaves.
        #expect(data.signIn(as: "uid-a", unfinished: []) == .adopt)
        data.account = "uid-a" // The stale sign-in binds it.
        data.signedOut(unfinished: [])
        #expect(data.account == nil)
        #expect(data.syncedAccount == nil)
    }

    @Test func aLostSessionKeepsTheDetailsWithTheirAccount() {
        var data = AppSnapshot(hasSeenOnboarding: true, user: UserProfile(name: "Alex"), account: "uid-a",
                               syncedAccount: "uid-a")
        data.signedOut(unfinished: [])
        #expect(data.account == "uid-a")
        var circle = AppSnapshot(hasSeenOnboarding: true, account: "uid-a")
        circle.contacts = [EmergencyContact(id: "c1", name: "Sam", phone: "+442079570011", relationship: "Friend")]
        circle.signedOut(unfinished: [])
        #expect(circle.account == "uid-a")
    }

    @Test func anUnfinishedEmergencyKeepsTheBinding() {
        var data = AppSnapshot(hasSeenOnboarding: true, account: "uid-a")
        let event = EmergencyEvent(id: "e1", kind: .manualSOS, triggeredAt: .now, location: nil)
        data.signedOut(unfinished: [event])
        #expect(data.account == "uid-a")
    }
}

/// R4: the emergency screens ask for the owner's sign-in while the emergency on them cannot go out.
@Suite struct WaitingForTheAccount {
    let event = EmergencyEvent(id: "e1", kind: .manualSOS, triggeredAt: .now, location: nil, ownerUID: "uid-a")
    let later = Date.now.addingTimeInterval(10)

    @Test func anActiveEmergencyWaitsWhileItsOwnerIsNotSignedIn() {
        let counting = EmergencySnapshot(current: .countdown(event, deadline: later, remote: .pending))
        #expect(counting.waitsForAccount(holder: "uid-a", signedIn: nil))
        #expect(counting.waitsForAccount(holder: "uid-a", signedIn: "uid-b"))
        #expect(!counting.waitsForAccount(holder: "uid-a", signedIn: "uid-a"))
        let alerting = EmergencySnapshot(current: .alerting(event, attempts: [], since: later, remote: .confirmed))
        #expect(alerting.waitsForAccount(holder: nil, signedIn: nil))
    }

    @Test func aResolvedScreenWaitsOnlyWhileItsCancelOrAllClearIsUnsent() {
        let record = EmergencyRecord(event: event, outcome: .cancelled, resolvedAt: later, attempts: [])
        let sending = EmergencySnapshot(current: .resolved(event, outcome: .cancelled, at: later, remote: .pending),
                                        outbox: [PendingResolution(record: record)])
        #expect(sending.waitsForAccount(holder: "uid-a", signedIn: nil))
        let delivered = EmergencySnapshot(current: .resolved(event, outcome: .cancelled, at: later, remote: .confirmed))
        #expect(!delivered.waitsForAccount(holder: "uid-a", signedIn: nil))
    }

    @Test func nothingToSendWaitsForNobody() {
        let noCircle = EmergencySnapshot(current: .countdown(event, deadline: later, remote: .noCircle))
        #expect(!noCircle.waitsForAccount(holder: "uid-a", signedIn: nil))
        #expect(!EmergencySnapshot().waitsForAccount(holder: "uid-a", signedIn: nil))
        // An unowned emergency goes out as the account holding the details.
        var unowned = event
        unowned.ownerUID = nil
        let held = EmergencySnapshot(current: .countdown(unowned, deadline: later, remote: .pending))
        #expect(!held.waitsForAccount(holder: "uid-a", signedIn: "uid-a"))
        #expect(held.waitsForAccount(holder: "uid-a", signedIn: "uid-b"))
    }
}

@Suite struct RegistrationSessions {
    private func ids() -> () -> String {
        var n = 0
        return { n += 1; return "session-\(n)-aaaaaaaaaaaa" }
    }

    @Test func aRelaunchKeepsTheSessionSoSignOutFencesThePreviousProcess() throws {
        let next = ids()
        var sessions = PushSessions()
        let s0 = sessions.session(for: "a", newID: next)
        // The app is killed while the server still runs s0's registration; the next launch decodes the ledger.
        var relaunched = try JSONDecoder().decode(PushSessions.self, from: JSONEncoder().encode(sessions))
        #expect(relaunched.session(for: "a", newID: next) == s0)
        #expect(relaunched.beginSignOut(of: "a") == [s0], "the sign-out fences the session the old process used")
    }

    @Test func aTimedOutSignOutMarkerNeverPoisonsTheNextRegistration() {
        let next = ids()
        var sessions = PushSessions()
        let s = sessions.session(for: "a", newID: next)
        // Sign-out writes s's marker offline; the wait times out and the person stays signed in.
        #expect(sessions.beginSignOut(of: "a") == [s])
        // The abandoned write may land later, so registration resumes with a new session.
        let resumed = sessions.session(for: "a", newID: next)
        #expect(resumed != s)
        // The next sign-out fences both; one written marker leaves the other on record.
        #expect(sessions.beginSignOut(of: "a") == [s, resumed])
        sessions.ended(s)
        #expect(sessions.ending == [resumed])
    }

    @Test func aSessionRefusedAsEndedIsReplacedOnlyWhileItIsCurrent() {
        let next = ids()
        var sessions = PushSessions()
        let s = sessions.session(for: "a", newID: next)
        let fresh = sessions.refusedAsEnded(s, newID: next)
        #expect(fresh != s && sessions.current == fresh)
        #expect(sessions.refusedAsEnded(s, newID: next) == fresh, "an old refusal does not rotate again")
        #expect(sessions.session(for: "b", newID: next).uid == "b", "another account never reuses a's session")
        #expect(sessions.beginSignOut(of: "a") == [fresh], "a's last session waits for a's own sign-out")
    }
}

@Suite struct RegistrationDuringSignOut {
    @Test func aRetryWhileTheMarkerIsBeingWrittenRegistersNothing() {
        var gate = RegistrationGate()
        #expect(gate.allowsRegistration(of: "a"))
        gate.beginSignOut(of: "a")
        // Connectivity comes back mid sign-out while the app still reads as signed in as a.
        #expect(!gate.allowsRegistration(of: "a"))
        gate.authChanged(to: "a") // a listener repeat for the same account changes nothing
        #expect(!gate.allowsRegistration(of: "a"))
        // Sign-out finished: Firebase reports nobody; the next real sign-in registers again.
        gate.authChanged(to: nil)
        #expect(gate.allowsRegistration(of: "a"))
    }

    @Test func aFailedSignOutAllowsRegistrationAgain() {
        var gate = RegistrationGate()
        gate.beginSignOut(of: "a")
        gate.signOutFailed()
        #expect(gate.allowsRegistration(of: "a"))
        #expect(!gate.allowsRegistration(of: nil))
    }

    @Test func anotherAccountIsNeverHeldByASignOut() {
        var gate = RegistrationGate()
        gate.beginSignOut(of: "a")
        #expect(gate.allowsRegistration(of: "b"))
        gate.authChanged(to: "b")
        #expect(gate.signingOut == nil)
    }
}

@Suite struct LeavingThePhoneGuard {
    @Test func aSignInQueuedBeforeSignOutIsNeverAdoptedAfterTheClear() {
        var guardian = SignOutGuard()
        #expect(guardian.admitsSignIn)
        guardian.begin()
        let before = guardian.generation
        guardian.cleared()
        // The stale `.signedIn` the stream queued before sign-out arrives now: not adopted, nothing synced.
        #expect(!guardian.admitsSignIn)
        #expect(!guardian.mayApplySync(startedAt: before), "a sync that started before the clear is never applied")
        // The stream reports the sign-out: a real sign-in afterwards (same account or another) is adopted.
        guardian.authReportedSignedOut()
        #expect(guardian.admitsSignIn)
        #expect(guardian.mayApplySync(startedAt: guardian.generation))
    }

    @Test func aLeaveThatFailedAdmitsTheStillSignedInAccountAgain() {
        var guardian = SignOutGuard()
        guardian.begin()
        guardian.failed()
        #expect(guardian.admitsSignIn && guardian.mayApplySync(startedAt: guardian.generation))
    }
}
