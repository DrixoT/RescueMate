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
        var alert = try #require(IncomingAlert(read(["updatedAt": Date(timeIntervalSince1970: 9_000)]), isLive: true))
        #expect(alert.alertedAt == alerting)
        // The first read cannot say when its location was written, only that it was not before the arm.
        #expect(alert.location?.timestamp == created)

        // A response bumps `updatedAt` without a new fix: the fix keeps its age.
        alert.apply(.server(read(["updatedAt": Date(timeIntervalSince1970: 9_100)])))
        #expect(alert.location?.timestamp == created)
        #expect(alert.location?.latitude == 37.8)

        // They moved: the screen follows, and the fix is as old as the write that carried it.
        let moved = Date(timeIntervalSince1970: 9_200)
        alert.apply(.server(read(["location": ["latitude": 37.81, "longitude": -122.41, "accuracy": 5.0],
                                  "updatedAt": moved])))
        #expect(alert.location == Coordinate(latitude: 37.81, longitude: -122.41, accuracy: 5, timestamp: moved))
        #expect(alert.alertedAt == alerting)
        #expect(alert.isLive)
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
