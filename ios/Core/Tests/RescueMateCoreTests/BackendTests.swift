import Foundation
import Testing
@testable import RescueMateCore

@Suite struct RefusalReasons {
    /// Every reason in the contract's table, with its permanence.
    static let contract: [(reason: String, permanent: Bool)] = [
        ("unauthenticated", true), ("app-check", true), ("invalid", true), ("not-found", true),
        ("already-alerting", true), ("already-ended", true), ("not-alerted", true), ("too-old", true),
        ("rate-limited", true), ("unavailable", false), ("internal", false),
    ]

    @Test(arguments: contract) func followsTheContract(_ row: (reason: String, permanent: Bool)) {
        let refusal = Refusal(reason: row.reason, message: "Server words.")
        #expect((refusal != nil) == row.permanent)
        if let refusal {
            #expect(refusal.code == row.reason)
            #expect(refusal.message == "Server words.")
        }
    }

    @Test func coversEveryReason() {
        #expect(Set(Self.contract.filter(\.permanent).map(\.reason)) == Refusal.permanentReasons)
    }

    @Test func missingOrUnknownReasonIsTransient() {
        #expect(Refusal(reason: nil, message: "x") == nil)
        #expect(Refusal(reason: "something-new", message: "x") == nil)
        #expect(Refusal(reason: "", message: "x") == nil)
    }

    @Test func blankMessageGetsASentence() {
        #expect(Refusal(reason: "rate-limited", message: "  ")?.message == Refusal.fallbackMessage)
        #expect(Refusal(reason: "rate-limited", message: nil)?.message == Refusal.fallbackMessage)
    }

    @Test func alreadyAlertingMatchesTheMachine() {
        #expect(Refusal(reason: Refusal.alreadyAlerting, message: nil)?.code == Refusal.alreadyAlerting)
    }
}

@Suite struct ArmPayloads {
    let event = EmergencyEvent(id: "3F2504E0-4F89-41D3-9A0C-0305E82C3301", kind: .fallDetected,
                               triggeredAt: Date(timeIntervalSince1970: 1_000),
                               location: Coordinate(latitude: 51.5, longitude: -0.12, accuracy: 8,
                                                    timestamp: Date(timeIntervalSince1970: 1_000)))

    func contact(_ n: Int, phone: String? = nil, relationship: String = "Friend") -> EmergencyContact {
        EmergencyContact(id: "c\(n)", name: "Person \(n)", phone: phone ?? "+4420795700\(10 + n)",
                         relationship: relationship)
    }

    @Test func buildsTheContractShape() throws {
        let request = ArmRequest(event: event, deadline: Date(timeIntervalSince1970: 1_060.5))
        let payload = try #require(ArmPayload(request, senderName: " Alex ", circle: [contact(1)],
                                              medical: nil, locale: "en-GB"))
        #expect(payload.id == "3f2504e0-4f89-41d3-9a0c-0305e82c3301")
        #expect(payload.trigger == "fall")
        #expect(payload.deadline == 1_060_500)
        #expect(payload.location == .init(latitude: 51.5, longitude: -0.12, accuracy: 8))
        #expect(payload.contacts == [.init(name: "Person 1", phone: "+442079570011", relationship: "Friend")])
        #expect(payload.person == .init(name: "Alex", medical: nil))

        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as? [String: Any]
        #expect(Set(json.map { Array($0.keys) } ?? []) == ["id", "trigger", "deadline", "location", "contacts", "person", "locale"])
        #expect((json?["person"] as? [String: Any])?["medical"] == nil)
    }

    @Test(arguments: [nil, "invalid/id", "__\u{0301}reserved__", String(repeating: "🌍", count: 65)] as [String?])
    func unlinkedAndInvalidContactsOmitTheUID(_ uid: String?) throws {
        var person = contact(1)
        person.linkedUID = uid
        let request = ArmRequest(event: event, deadline: .now)
        let payload = try #require(ArmPayload(request, senderName: "Alex", circle: [person, contact(2)],
                                              medical: nil, locale: "en-GB"))
        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as? [String: Any])
        let contacts = try #require(json["contacts"] as? [[String: Any]])
        #expect(contacts.count == 2)
        #expect(contacts.allSatisfy { !$0.keys.contains("uid") })
    }

    @Test func linkedContactEncodesItsUID() throws {
        var person = contact(1)
        person.linkedUID = "linked-account"
        let request = ArmRequest(event: event, deadline: .now)
        let payload = try #require(ArmPayload(request, senderName: "Alex", circle: [person],
                                              medical: nil, locale: "en-GB"))
        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as? [String: Any])
        let contacts = try #require(json["contacts"] as? [[String: Any]])
        #expect(contacts.first?["uid"] as? String == "linked-account")
    }

    @Test func triggersMapOneToOne() {
        #expect(ArmPayload.trigger(.manualSOS) == "sos")
        #expect(ArmPayload.trigger(.fallDetected) == "fall")
        #expect(ArmPayload.trigger(.abnormalHeartRate) == "heartRate")
        var incoming = event
        incoming.kind = .incoming
        #expect(ArmPayload(ArmRequest(event: incoming, deadline: .now), senderName: "A", circle: [contact(1)],
                           medical: nil, locale: "en") == nil)
    }

    @Test func keepsWithinTheContractLimits() throws {
        let circle = (1...7).map { contact($0) } + [contact(8, phone: "+442079570011")]
        var long = contact(9, relationship: "  ")
        long.name = String(repeating: "n", count: 140)
        let payload = try #require(ArmPayload(ArmRequest(event: event, deadline: .now), senderName: "",
                                              circle: [long] + circle, medical: nil, locale: "en"))
        #expect(payload.contacts.count == 5)
        #expect(payload.contacts[0].name.count == 100)
        #expect(payload.contacts[0].relationship == "Contact")
        #expect(Set(payload.contacts.map(\.phone)).count == 5)
        #expect(payload.person.name == "A RescueMate user")
    }

    @Test func dropsANegativeAccuracy() throws {
        var unknown = event
        unknown.location?.accuracy = -1
        let payload = try #require(ArmPayload(ArmRequest(event: unknown, deadline: .now), senderName: "A",
                                              circle: [contact(1)], medical: nil, locale: "en"))
        #expect(payload.location?.accuracy == nil)
    }

    @Test func medicalIsTrimmedToTheContract() throws {
        let profile = MedicalProfile(bloodType: .oNegative, conditions: ["Asthma", " ", "A", "B", "C", "D"],
                                     medications: [Medication(name: String(repeating: "m", count: 60))])
        let medical = try #require(ArmPayload.medical(profile))
        #expect(medical.bloodType == "O-")
        #expect(medical.conditions == ["Asthma", "A", "B", "C"])
        #expect(medical.medications?.first?.count == 45)
        #expect(medical.allergies == nil)
        #expect(ArmPayload.medical(MedicalProfile()) == nil)
    }
}

@Suite struct Progress {
    let circle = [
        EmergencyContact(id: "maya", name: "Maya", phone: "+14155550101", relationship: "Sister"),
        EmergencyContact(id: "sam", name: "Sam", phone: "+14155550102", relationship: "Partner"),
    ]
    let phones = ["+14155550101", "+14155550102"]
    let now = Date(timeIntervalSince1970: 5_000)

    func attempt(_ index: Int, _ channel: String, _ status: String, purpose: String = "alert") -> RemoteAttempt {
        RemoteAttempt(contactIndex: index, channel: channel, purpose: purpose, status: status,
                      updatedAt: Date(timeIntervalSince1970: 4_000), failureReason: nil)
    }

    func progress(_ status: String, _ attempts: [RemoteAttempt], failure: String? = nil) -> [ContactAttempt]? {
        EmergencyProgress.attempts(status: status, armedPhones: phones, circle: circle, attempts: attempts,
                                   failureReason: failure, at: now)
    }

    @Test func nothingWhileArmedOrCancelled() {
        #expect(progress("armed", []) == nil)
        #expect(progress("cancelled", [attempt(0, "sms", "texted")]) == nil)
    }

    @Test func alertingWithNoAttemptQueuesEveryone() {
        #expect(progress("alerting", [])?.map(\.status) == [.queued, .queued])
        #expect(progress("alerting", [])?.map(\.contactID) == ["maya", "sam"])
    }

    @Test func bestEvidenceWinsPerContact() {
        let result = progress("alerting", [
            attempt(0, "call", "noAnswer"), attempt(0, "sms", "delivered"), attempt(0, "push", "queued"),
            attempt(1, "call", "calling"), attempt(1, "sms", "failed"),
            attempt(1, "sms", "texted", purpose: "allClear"),
        ])
        #expect(result?.map(\.status) == [.texted, .calling])
    }

    @Test func reachedBeatsEverything() {
        #expect(progress("resolved", [attempt(0, "sms", "texted"), attempt(0, "call", "reached")])?.first?.status
            == .reached)
    }

    @Test func failedEmergencyMarksTheUnreached() {
        let result = progress("failed", [attempt(0, "sms", "texted")], failure: "Calls could not be placed.")
        #expect(result?.map(\.status) == [.texted, .failed(reason: "Calls could not be placed.")])
    }

    @Test func aContactNoLongerInTheCircleKeepsItsPlace() {
        let result = EmergencyProgress.attempts(status: "alerting", armedPhones: phones, circle: [circle[1]],
                                                attempts: [], failureReason: nil, at: now)
        #expect(result?.map(\.contactID) == ["armed-0", "sam"])
    }

    @Test func readsAttemptDocuments() {
        #expect(RemoteAttempt(["contactIndex": 1, "channel": "sms", "purpose": "alert", "status": "texted"])?
            .contactIndex == 1)
        #expect(RemoteAttempt(["contactIndex": -1, "channel": "sms", "purpose": "alert", "status": "texted"]) == nil)
        #expect(RemoteAttempt(["channel": "sms", "purpose": "alert", "status": "texted"]) == nil)
    }
}

@Suite struct Incoming {
    let id = "3f2504e0-4f89-41d3-9a0c-0305e82c3301"
    let at = Date(timeIntervalSince1970: 9_000)

    var fields: [String: Any] {
        ["id": id, "ownerUid": "owner", "linkedUids": ["me"], "status": "alerting", "trigger": "sos",
         "person": ["name": "Maya"], "location": ["latitude": 37.8, "longitude": -122.4, "accuracy": 9.0],
         "createdAt": at, "alertingAt": at.addingTimeInterval(60), "updatedAt": at.addingTimeInterval(90)]
    }

    @Test func readsAValidDocument() throws {
        let alert = try #require(IncomingEmergency(ownerUID: "owner", id: id, fields: fields, viewerUID: "me"))
        #expect(alert.senderName == "Maya")
        #expect(alert.kind == .manualSOS)
        #expect(alert.location == Coordinate(latitude: 37.8, longitude: -122.4, accuracy: 9, timestamp: at))
        #expect(alert.needsHelp)
    }

    @Test func rejectsAnythingOff() {
        func with(_ key: String, _ value: Any?) -> [String: Any] {
            var copy = fields
            copy[key] = value
            return copy
        }
        let bad: [[String: Any]] = [
            with("id", "other"), with("ownerUid", "someone"), with("linkedUids", ["other"]),
            with("status", "armed"), with("status", "cancelled"), with("trigger", "incoming"),
            with("person", ["name": "  "]), with("person", nil),
        ]
        for fields in bad {
            #expect(IncomingEmergency(ownerUID: "owner", id: id, fields: fields, viewerUID: "me") == nil)
        }
        #expect(IncomingEmergency(ownerUID: "owner", id: id.uppercased(), fields: fields, viewerUID: "me") == nil)
        #expect(IncomingEmergency(ownerUID: "own/er", id: id, fields: fields, viewerUID: "me") == nil)
        #expect(IncomingEmergency(ownerUID: "me", id: id, fields: fields, viewerUID: "me") == nil)
    }

    @Test func dropsAnUnusableLocation() throws {
        var zero = fields
        zero["location"] = ["latitude": 0.0, "longitude": 0.0]
        #expect(try #require(IncomingEmergency(ownerUID: "owner", id: id, fields: zero, viewerUID: "me")).location
            == nil)
    }

    @Test func resolvedNeedsNoHelp() throws {
        var resolved = fields
        resolved["status"] = "resolved"
        #expect(try !#require(IncomingEmergency(ownerUID: "owner", id: id, fields: resolved, viewerUID: "me"))
            .needsHelp)
    }
}

@Suite struct SharedMedical {
    @Test func readsAFullDocument() throws {
        let medical = try #require(IncomingMedical(fields: [
            "bloodType": "O+", "conditions": ["Type 1 diabetes"], "medications": [" Insulin "],
            "allergies": ["Penicillin", "Latex"],
        ]))
        #expect(medical == IncomingMedical(bloodType: "O+", conditions: ["Type 1 diabetes"], medications: ["Insulin"],
                                           allergies: ["Penicillin", "Latex"]))
    }

    @Test func dropsOverLongAndWrongTypedFields() throws {
        let medical = try #require(IncomingMedical(fields: [
            "bloodType": String(repeating: "A", count: 13),
            "conditions": "Asthma",
            "medications": [42, "", String(repeating: "m", count: 46), String(repeating: "m", count: 45)],
            "allergies": ["1", "2", "3", "4", "5"],
        ]))
        #expect(medical.bloodType == nil)
        #expect(medical.conditions.isEmpty)
        #expect(medical.medications == [String(repeating: "m", count: 45)])
        #expect(medical.allergies == ["1", "2", "3", "4"])
    }

    @Test func nothingLeftIsNil() {
        #expect(IncomingMedical(fields: [:]) == nil)
        #expect(IncomingMedical(fields: ["bloodType": " ", "allergies": [""], "conditions": [7]]) == nil)
    }
}

@Suite struct Accounts {
    @Test func mapsFirebaseCodes() {
        #expect(AccountError(firebaseAuthCode: 17020) == .offline)
        #expect(AccountError(firebaseAuthCode: 17009) == .wrongCredentials)
        #expect(AccountError(firebaseAuthCode: 17004) == .wrongCredentials)
        #expect(AccountError(firebaseAuthCode: 17007) == .emailInUse)
        #expect(AccountError(firebaseAuthCode: 17026) == .weakPassword)
        #expect(AccountError(firebaseAuthCode: 17008) == .invalidEmail)
        #expect(AccountError(firebaseAuthCode: 17010) == .tooManyAttempts)
        #expect(AccountError(firebaseAuthCode: 17005) == .disabled)
        #expect(AccountError(firebaseAuthCode: 17012) == .otherSignInMethod)
        #expect(AccountError(firebaseAuthCode: 17014) == .needsRecentSignIn)
        #expect(AccountError(firebaseAuthCode: 17023) == .notConfigured)
        #expect(AccountError(firebaseAuthCode: 1) == .failed)
    }

    @Test func everyCaseHasASentence() {
        let all: [AccountError] = [.offline, .wrongCredentials, .emailInUse, .weakPassword, .invalidEmail,
                                   .tooManyAttempts, .disabled, .otherSignInMethod, .needsRecentSignIn,
                                   .notConfigured, .deletionFailed, .failed]
        for error in all { #expect(error.message.hasSuffix(".")) }
    }
}

@Suite struct Sync {
    let maya = EmergencyContact(id: "maya", name: "Maya", phone: "+14155550101", relationship: "Sister")
    let sam = EmergencyContact(id: "sam", name: "Sam", phone: "+14155550102", relationship: "Partner")
    let jo = EmergencyContact(id: "jo", name: "Jo", phone: "+14155550103", relationship: "Friend")

    @Test func firstSignInMergesAndKeepsBoth() {
        let local = CloudRecord(user: UserProfile(name: "Alex", updatedAt: Date(timeIntervalSince1970: 10)),
                                medical: nil, contacts: [maya])
        let remote = CloudRecord(user: UserProfile(name: "Alexandra", updatedAt: Date(timeIntervalSince1970: 20)),
                                 medical: MedicalProfile(bloodType: .aPositive), contacts: [sam, maya])
        let (record, upload) = CloudMerge.reconcile(local: local, remote: remote, isFirstSync: true,
                                                    hasLocalChanges: false)
        #expect(record.user?.name == "Alexandra")
        #expect(record.medical?.bloodType == .aPositive)
        #expect(record.contacts.map(\.id) == ["maya", "sam"])
        #expect(record.contacts.map(\.priority) == [1, 2])
        #expect(upload)
    }

    @Test func firstSyncRestoresALinkForTheSamePhone() {
        var backedUpMaya = maya
        backedUpMaya.id = "maya-other-device"
        backedUpMaya.phone = "+1 (415) 555-0101"
        backedUpMaya.linkedUID = "maya-account"
        let (record, upload) = CloudMerge.reconcile(local: CloudRecord(contacts: [sam, maya]),
                                                    remote: CloudRecord(contacts: [backedUpMaya]),
                                                    isFirstSync: true, hasLocalChanges: false)
        var expected = maya
        expected.linkedUID = backedUpMaya.linkedUID
        #expect(record.contacts == [sam, expected].renumbered())
        #expect(upload)
    }

    @Test func syncKeepsALinkClearedAfterANumberChange() {
        var backedUpMaya = maya
        backedUpMaya.linkedUID = "maya-account"
        var editedMaya = maya
        editedMaya.phone = "+14155550104"
        for first in [true, false] {
            let (record, upload) = CloudMerge.reconcile(local: CloudRecord(contacts: [editedMaya]),
                                                        remote: CloudRecord(contacts: [backedUpMaya]),
                                                        isFirstSync: first, hasLocalChanges: true)
            #expect(record.contacts == [editedMaya])
            #expect(upload)
        }
    }

    @Test func anEmptyServerNeverDeletesTheCircle() {
        let local = CloudRecord(contacts: [maya, sam])
        for (first, changed) in [(true, false), (false, false), (false, true)] {
            let (record, upload) = CloudMerge.reconcile(local: local, remote: CloudRecord(), isFirstSync: first,
                                                        hasLocalChanges: changed)
            #expect(record.contacts.map(\.id) == ["maya", "sam"])
            #expect(upload)
        }
    }

    @Test func localEditsWinUntilUploaded() {
        let (record, upload) = CloudMerge.reconcile(local: CloudRecord(contacts: [jo]),
                                                    remote: CloudRecord(contacts: [maya, sam]),
                                                    isFirstSync: false, hasLocalChanges: true)
        #expect(record.contacts.map(\.id) == ["jo"])
        #expect(upload)
    }

    @Test func otherwiseTheServerIsTheLatestWrite() {
        let (record, upload) = CloudMerge.reconcile(local: CloudRecord(contacts: [maya]),
                                                    remote: CloudRecord(contacts: [sam, jo]),
                                                    isFirstSync: false, hasLocalChanges: false)
        #expect(record.contacts.map(\.id) == ["sam", "jo"])
        #expect(!upload)
    }

    @Test func blankMedicalCountsAsNone() {
        #expect(MedicalProfile(userID: "u", baselineHeartRate: 64).isEmpty)
        #expect(!MedicalProfile(allergies: ["Latex"]).isEmpty)
        var snapshot = AppSnapshot()
        snapshot.medical.userID = "u"
        #expect(snapshot.cloudRecord.medical == nil)
    }
}

@Suite struct Settings {
    @Test func countdownStaysWithinWhatTheBackendTakes() throws {
        #expect(AppSettings(countdownSeconds: 5).countdownSeconds == 30)
        #expect(AppSettings(countdownSeconds: 3_600).countdownSeconds == 900)
        var settings = AppSettings()
        settings.countdownSeconds = 1_000
        #expect(settings.countdownSeconds == 900)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"countdownSeconds": 2}"#.utf8))
        #expect(decoded.countdownSeconds == 30)
    }

    @Test func fixesOlderThanThirtySecondsAreStale() {
        let now = Date(timeIntervalSince1970: 100)
        let fix = Coordinate(latitude: 1, longitude: 1, accuracy: 5, timestamp: now.addingTimeInterval(-30))
        #expect(fix.isFresh(at: now))
        #expect(!fix.isFresh(at: now.addingTimeInterval(1)))
        #expect(!Coordinate(latitude: 1, longitude: 1, accuracy: 5, timestamp: now.addingTimeInterval(5))
            .isFresh(at: now))
    }

    @Test func oldSnapshotsDecodeWithoutSyncFields() throws {
        let snapshot = try JSONDecoder().decode(AppSnapshot.self, from: Data("{}".utf8))
        #expect(snapshot.syncedAccount == nil)
        #expect(!snapshot.hasUnsyncedChanges)
    }
}

/// The server checks `ownerUid` against the token the request actually went out with, so an account switch
/// between the app's own check and the SDK's token fetch is refused instead of acting as the wrong person.
@Suite struct OwnerInRequests {
    let event = EmergencyEvent(id: "3F2504E0-4F89-41D3-9A0C-0305E82C3301", kind: .manualSOS,
                               triggeredAt: Date(timeIntervalSince1970: 1_000), location: nil, ownerUID: "uid-a")

    func json(_ value: some Encodable) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any] ?? [:]
    }

    @Test func theArmNamesItsOwner() throws {
        let circle = [EmergencyContact(id: "c1", name: "Sam", phone: "+442079570011", relationship: "Friend")]
        let payload = try #require(ArmPayload(ArmRequest(event: event, deadline: Date(timeIntervalSince1970: 1_010)),
                                              senderName: "Alex", circle: circle, medical: nil, locale: "en-GB"))
        #expect(try json(payload)["ownerUid"] as? String == "uid-a")
    }

    @Test func everyLaterCallNamesItsOwner() throws {
        let id = event.id
        let fix = ArmPayload.Location(latitude: 51.5, longitude: -0.12, accuracy: 8)
        let cancel = try json(EmergencyCall(id: id, owner: "uid-a"))
        #expect(cancel as NSDictionary == ["id": id.lowercased(), "ownerUid": "uid-a"] as NSDictionary)
        let location = try json(EmergencyCall(id: id, owner: "uid-a", location: fix))
        #expect(location["ownerUid"] as? String == "uid-a")
        #expect(location["location"] as? NSDictionary == ["latitude": 51.5, "longitude": -0.12, "accuracy": 8] as NSDictionary)
        let resolve = try json(EmergencyCall.resolve(id: id, owner: "uid-a"))
        #expect(resolve as NSDictionary == ["id": id.lowercased(), "ownerUid": "uid-a", "outcome": "safe"] as NSDictionary)
    }

    @Test func anUnknownOwnerIsLeftOut() throws {
        var unowned = event
        unowned.ownerUID = nil
        let payload = try #require(ArmPayload(ArmRequest(event: unowned, deadline: Date(timeIntervalSince1970: 1_010)),
                                              senderName: "Alex", circle: [], medical: nil, locale: "en-GB"))
        #expect(try json(payload)["ownerUid"] == nil)
        #expect(try json(EmergencyCall(id: event.id, owner: nil)).keys.sorted() == ["id"])
    }

    @Test func aWrongAccountRefusalIsTransient() {
        #expect(!Refusal.permanentReasons.contains("wrong-account"))
        #expect(Refusal(reason: "wrong-account", message: "Signed in as someone else.") == nil)
    }
}
