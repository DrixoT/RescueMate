import Foundation
import Testing
@testable import RescueMateCore

@Suite struct Phone {
    @Test(arguments: [
        ("+1 (415) 555-0100", "+14155550100"),
        ("+44 20 7946 0958", "+442079460958"),
        ("0044 20 7946 0958", "+442079460958"),
        ("+65 9123 4567", "+6591234567"),          // 10 digits with +: must not become +1 (Android V7)
        ("+45 12 34 56 78", "+4512345678"),
    ])
    func international(raw: String, e164: String) throws {
        #expect(try Validation.phone(raw) == e164)
    }

    @Test(arguments: [
        ("(415) 555-0100", "1", "+14155550100"),
        ("1 415 555 0100", "1", "+14155550100"),
        ("020 7946 0958", "44", "+442079460958"),
        ("06 1234 5678", "39", "+390612345678"),   // Italy keeps its leading 0
        ("98765 43210", "91", "+919876543210"),
    ])
    func national(raw: String, code: String, e164: String) throws {
        #expect(try Validation.phone(raw, defaultCallingCode: code) == e164)
    }

    @Test func nationalWithoutACountryCodeIsRejectedNotGuessed() {
        #expect(throws: ValidationError.invalid("Add the country code, starting with +.")) {
            try Validation.phone("6591234567")
        }
    }

    @Test(arguments: ["", "   ", "+", "+0123456789", "+12345", "+1234567890123456", "+1 415 555 01OO", "++14155550100"])
    func rejected(raw: String) {
        #expect(throws: ValidationError.self) { try Validation.phone(raw) }
    }
}

extension Phone {
    /// The numbers `functions/test/fixtures/phones.json` lists, which the backend's libphonenumber check is
    /// tested against too: both sides accept `dialable` and refuse `notDialable`. `serverOnly` are refused by
    /// the backend and accepted here (no metadata outside North America); the backend records them as failed
    /// per contact instead of refusing the whole alert.
    @Test func northAmericanNumbersMatchTheBackendsDialableRule() throws {
        let url = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../../../functions/test/fixtures/phones.json").standardized
        let fixture = try JSONDecoder().decode([String: [String]].self, from: Data(contentsOf: url).filteredComment())
        for phone in fixture["dialable"] ?? [] { #expect(throws: Never.self, "\(phone)") { try Validation.phone(phone) } }
        for phone in fixture["notDialable"] ?? [] {
            #expect(throws: ValidationError.self, "\(phone)") { try Validation.phone(phone) }
        }
        for phone in fixture["serverOnly"] ?? [] { #expect((try? Validation.phone(phone)) != nil, "known difference") }
        #expect((fixture["dialable"]?.count ?? 0) > 10 && (fixture["notDialable"]?.count ?? 0) > 20)
    }
}

private extension Data {
    /// The fixture's "comment" is a string, not a list: drop it before decoding the lists.
    func filteredComment() throws -> Data {
        var object = try JSONSerialization.jsonObject(with: self) as? [String: Any] ?? [:]
        object["comment"] = nil
        return try JSONSerialization.data(withJSONObject: object)
    }
}

@Suite struct Fields {
    @Test func namesAcceptEveryScript() throws {
        #expect(try Validation.name("  José Álvarez ") == "José Álvarez")
        #expect(try Validation.name("李明") == "李明")
        #expect(try Validation.name("Q") == "Q")
        #expect(throws: ValidationError.self) { try Validation.name("   ") }
        #expect(throws: ValidationError.self) { try Validation.name(String(repeating: "a", count: 101)) }
    }

    @Test func email() throws {
        #expect(try Validation.email(" Maya@Example.com ") == "maya@example.com")
        #expect(try Validation.email("") == nil)
        for bad in ["maya", "maya@", "@example.com", "maya@example", "ma ya@example.com", "a@b@c.com", "a@.com"] {
            #expect(throws: ValidationError.self) { try Validation.email(bad) }
        }
    }

    @Test func password() throws {
        #expect(try Validation.password("correct horse") == "correct horse")
        #expect(throws: ValidationError.self) { try Validation.password("short") }
    }

    @Test func dateOfBirth() throws {
        let today = BirthDate(day: 28, month: 11, year: 2026)
        #expect(try Validation.dateOfBirth(BirthDate(day: 28, month: 11, year: 2026), today: today) == today)
        #expect(try Validation.dateOfBirth(BirthDate(day: 1, month: 1, year: 2015), today: today).year == 2015,
                "no 18+ gate")
        #expect(throws: ValidationError.self) { try Validation.dateOfBirth(BirthDate(day: 29, month: 11, year: 2026), today: today) }
        #expect(throws: ValidationError.self) { try Validation.dateOfBirth(BirthDate(day: 1, month: 1, year: 1875), today: today) }
    }

    @Test func birthDateText() {
        #expect(BirthDate("05/03/1990") == BirthDate(day: 5, month: 3, year: 1990))
        #expect(BirthDate(day: 5, month: 3, year: 1990).text == "05/03/1990")
        #expect(BirthDate("31/02/1990") == nil)
        #expect(BirthDate("1990-03-05") == nil)
    }

    @Test func restingHeartRate() throws {
        #expect(try Validation.restingHeartRate(30) == 30)
        #expect(try Validation.restingHeartRate(250) == 250)
        #expect(throws: ValidationError.self) { try Validation.restingHeartRate(29) }
    }
}

// MARK: - Firestore documents, shaped as Android writes them

private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(type, from: Data(json.utf8))
}

private func object(_ value: some Encodable) throws -> NSDictionary {
    try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as! NSDictionary
}

@Suite struct Firestore {
    /// The upload writes the medical document with exactly these fields, so a field cleared here is deleted
    /// there; an empty profile is uploaded as a blank one rather than skipped.
    @Test func clearedMedicalProfileAndOptionalFieldsStayClearedAcrossSyncAndRelaunch() throws {
        var full = MedicalProfile(userID: "u", dateOfBirth: BirthDate(day: 2, month: 1, year: 1990), bloodType: .oNegative,
                                  conditions: ["Asthma"], medications: [Medication(name: "Inhaler")], allergies: ["Nuts"],
                                  baselineBloodPressure: "120/80", emergencyNotes: "Notes", preferredHospital: "H",
                                  doctorName: "D", doctorPhone: "+14155550101", insuranceInfo: "I", isDNR: true,
                                  isOrganDonor: true)
        let written = try JSONSerialization.jsonObject(with: JSONEncoder().encode(full)) as! [String: Any]
        #expect(Set(written.keys) == Set(MedicalProfile.syncedFields), "every field the app writes is replaced or deleted")

        // The write itself: for a blank and a partly cleared profile every synced field is in the data (a field
        // missing from it is what Firestore's mask refuses), and the cleared ones are delete markers.
        let marker = "<delete>"
        var partial = full
        partial.doctorPhone = nil
        partial.emergencyNotes = nil
        for profile in [MedicalProfile(userID: "u"), partial] {
            let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(profile)) as! [String: Any]
            let fields = MedicalProfile.uploadFields(encoded: encoded, deleting: marker)
            #expect(Set(fields.keys) == Set(MedicalProfile.syncedFields))
            for field in MedicalProfile.syncedFields where encoded[field] == nil { #expect(fields[field] as? String == marker) }
        }
        let partialFields = MedicalProfile.uploadFields(
            encoded: try JSONSerialization.jsonObject(with: JSONEncoder().encode(partial)) as! [String: Any], deleting: marker)
        #expect(partialFields["doctorPhone"] as? String == marker && partialFields["emergencyNotes"] as? String == marker)
        #expect(partialFields["doctorName"] as? String == "D", "a kept field is written as is")

        // Clearing every detail on this phone is a local change the server must take, not "nothing to send".
        let remote = CloudRecord(medical: full)
        full = MedicalProfile(userID: "u")
        let local = CloudRecord(medical: full.isEmpty ? nil : full)
        let (record, upload) = CloudMerge.reconcile(local: local, remote: remote, isFirstSync: false, hasLocalChanges: true)
        #expect(record.medical == nil && upload)

        // Another phone that still holds the details takes the server's cleared (blank, present) document.
        let other = CloudMerge.reconcile(local: remote, remote: CloudRecord(medical: MedicalProfile(userID: "u")),
                                         isFirstSync: false, hasLocalChanges: false)
        #expect(other.record.medical?.isEmpty == true && !other.upload)
        var phone = AppSnapshot()
        phone.cloudRecord = other.record
        #expect(phone.medical.isEmpty && phone.cloudRecord.medical == nil)
    }

    @Test func contact() throws {
        let json = """
        {"id":"c1","name":"Maya Rivera","phoneNumber":"+14155550101","relationship":"Sister","priority":2,
         "verified":true,"email":"maya@example.com","primaryContact":true,"notificationPreference":"SMS_ONLY",
         "medicalKnowledge":"CERTIFIED","lastContactedTimestamp":1732800000000,"responseHistory":["USER_FINE"],
         "linkedUid":"maya-account"}
        """
        let contact = try decode(EmergencyContact.self, json)
        #expect(contact == EmergencyContact(id: "c1", name: "Maya Rivera", phone: "+14155550101", relationship: "Sister",
                                            priority: 2, isVerified: true, email: "maya@example.com", isPrimary: true,
                                            reach: .smsOnly, medicalKnowledge: .certified,
                                            lastContacted: Date(timeIntervalSince1970: 1_732_800_000),
                                            responseHistory: ["USER_FINE"], linkedUID: "maya-account"))
        #expect(try object(contact) == (try JSONSerialization.jsonObject(with: Data(json.utf8)) as! NSDictionary))
        #expect(try decode(EmergencyContact.self, String(data: JSONEncoder().encode(contact), encoding: .utf8)!) == contact)
    }

    @Test func partialContactKeepsDefaults() throws {
        let contact = try decode(EmergencyContact.self, #"{"id":"c2","name":"Sam","phoneNumber":"+15550100","lastContactedTimestamp":0,"priority":"x"}"#)
        #expect(contact.priority == 1)
        #expect(contact.reach == .all)
        #expect(contact.lastContacted == nil)
        #expect(contact.linkedUID == nil)
        #expect(try object(contact)["linkedUid"] == nil)
        #expect(try object(contact)["lastContactedTimestamp"] as? Int == 0)
    }

    @Test func medicalInfo() throws {
        let json = """
        {"userId":"u1","dateOfBirth":"14/07/1988","bloodType":"O-","knownConditions":["Asthma"],
         "currentMedications":[{"name":"Albuterol","dosage":"90 mcg","frequency":"As needed",
           "affectsHeartRate":true,"criticalMedication":true}],
         "allergies":["Penicillin"],"baselineHeartRate":64,"baselineBloodPressure":"118/76",
         "emergencyNotes":"Inhaler in left pocket.","preferredHospital":null,"doctorName":"Dr. Ortiz",
         "doctorPhone":"+14155550199","insuranceInfo":null,"dnrStatus":false,"organDonor":true}
        """
        let profile = try decode(MedicalProfile.self, json)
        #expect(profile.dateOfBirth == BirthDate(day: 14, month: 7, year: 1988))
        #expect(profile.bloodType == .oNegative)
        #expect(profile.medications == [Medication(name: "Albuterol", dosage: "90 mcg", frequency: "As needed",
                                                   affectsHeartRate: true, isCritical: true)])
        #expect(profile.isOrganDonor && !profile.isDNR)
        #expect(profile.summary == "Blood type O-. Conditions: Asthma. Allergies: Penicillin. Medications: Albuterol. Inhaler in left pocket.")
        let written = try object(profile)
        for key in ["knownConditions", "currentMedications", "dnrStatus", "organDonor", "userId"] {
            #expect(written[key] != nil, "writes Android's field \(key)")
        }
        #expect(try decode(MedicalProfile.self, String(data: JSONEncoder().encode(profile), encoding: .utf8)!) == profile)
    }

    @Test func sparseMedicalInfoFromTheAndroidReader() throws {
        // Android's own reader writes back only a few fields; "Unknown" is a blood type option there.
        let profile = try decode(MedicalProfile.self, #"{"bloodType":"Unknown","dateOfBirth":""}"#)
        #expect(profile == MedicalProfile())
        #expect(profile.summary == nil)
    }

    @Test func userProfile() throws {
        let json = #"{"name":"Alex Rivera","dateOfBirth":"02/09/1991","gender":"Female","phone":"+14155550100","updatedAt":1732800000123,"photoUrl":"https://example.com/p.jpg"}"#
        let user = try decode(UserProfile.self, json)
        #expect(user.photoURL == URL(string: "https://example.com/p.jpg"))
        #expect(user.updatedAt == Date(timeIntervalSince1970: 1_732_800_000.123))
        #expect(try object(user) == (try JSONSerialization.jsonObject(with: Data(json.utf8)) as! NSDictionary))
    }

    @Test func interactionLog() throws {
        let json = #"{"id":"l1","userId":"u1","timestamp":1732800000000,"summary":"Checked in after a fall.","transcript":"...","type":"OFFLINE"}"#
        let log = try decode(InteractionLog.self, json)
        #expect(log.mode == .onDevice)
        #expect(try object(log) == (try JSONSerialization.jsonObject(with: Data(json.utf8)) as! NSDictionary))
    }

    @Test func contactsRenumberFromCallOrder() {
        let contacts = [EmergencyContact(id: "b", name: "B", phone: "+1", relationship: "", priority: 7),
                        EmergencyContact(id: "a", name: "A", phone: "+1", relationship: "", priority: 1)].renumbered()
        #expect(contacts.map(\.priority) == [1, 2])
    }
}

// MARK: - Local store

@Suite struct Store {
    private func directory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "rescuemate-tests-\(UUID().uuidString)")
    }

    @Test func emptyThenRoundTrip() async throws {
        let store = LocalStore(directory: directory())
        #expect(try await store.load() == nil)

        let event = EmergencyEvent(id: "e1", kind: .fallDetected, triggeredAt: Date(timeIntervalSince1970: 1_800_000_000.25),
                                   location: nil)
        var snapshot = AppSnapshot(hasSeenOnboarding: true, isSetupComplete: true, user: UserProfile(name: "Alex"),
                                   contacts: [EmergencyContact(id: "c1", name: "Maya", phone: "+14155550101", relationship: "Sister")])
        snapshot.emergency = .countdown(event, deadline: event.triggeredAt.addingTimeInterval(60), remote: .pending)
        snapshot.outbox = [PendingResolution(record: EmergencyRecord(event: event, outcome: .cancelled,
                                                                     resolvedAt: event.triggeredAt, attempts: []),
                                             failures: 2)]
        try await store.save(snapshot)
        #expect(try await store.load() == snapshot)
    }

    @Test func fileIsProtectedUntilFirstUnlock() async throws {
        let store = LocalStore(directory: directory())
        try await store.save(AppSnapshot())
        let attributes = try FileManager.default.attributesOfItem(atPath: store.fileURL.path)
        #expect(attributes[.protectionKey] as? FileProtectionType == .completeUntilFirstUserAuthentication)
        #expect(try store.fileURL.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == false)
    }

    @Test func unreadableFileIsMovedAsideAndReported() async throws {
        let folder = directory()
        let store = LocalStore(directory: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: store.fileURL)

        do {
            _ = try await store.load()
            Issue.record("expected an error")
        } catch {
            guard case .unreadable(let aside) = error else { Issue.record("wrong error \(error)"); return }
            #expect(try Data(contentsOf: aside) == Data("{ not json".utf8), "kept untouched")
        }
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
        #expect(try await store.load() == nil)
    }

    @Test func accountDeletionErasesQuarantinedSnapshotsAndPersistentAccountCache() async throws {
        let folder = directory()
        let store = LocalStore(directory: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: store.fileURL)
        _ = try? await store.load()
        let other = folder.appending(path: "unrelated.json")
        try Data("{}".utf8).write(to: other)
        try await store.save(AppSnapshot(hasSeenOnboarding: true))

        try await store.erase()

        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(left == ["unrelated.json"], "the snapshot and every set-aside copy are gone")
        #expect(try await store.load() == nil)
    }

    @Test func erasingANeverCreatedStoreSucceedsButAnUnreadableFolderIsReported() async throws {
        try await LocalStore(directory: directory()).erase()
        let file = directory()
        try Data("x".utf8).write(to: file) // a file where the folder should be: it cannot be listed
        await #expect(throws: LocalStoreError.self) { try await LocalStore(directory: file).erase() }
    }

    @Test func unreadableEmergencyIsNotSilentlyDropped() async throws {
        let folder = directory()
        let store = LocalStore(directory: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"isSetupComplete":true,"emergency":{"countdown":{"broken":true}}}"#.utf8).write(to: store.fileURL)
        await #expect(throws: LocalStoreError.self) { try await store.load() }
    }

    @Test func aContactWithoutAnIDFailsTheFileInsteadOfEmptyingTheCircle() async throws {
        let folder = directory()
        let store = LocalStore(directory: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"contacts":[{"id":"c1","name":"Maya"},{"name":"No id"}]}"#.utf8).write(to: store.fileURL)
        await #expect(throws: LocalStoreError.self) { try await store.load() }
    }

    @Test func aFileThatCannotBeOpenedIsLeftAloneAndNotOverwritten() async throws {
        let folder = directory()
        let store = LocalStore(directory: folder)
        // A directory where the file should be: it exists but cannot be read, like a protected file before
        // the first unlock.
        try FileManager.default.createDirectory(at: store.fileURL, withIntermediateDirectories: true)
        do {
            _ = try await store.load()
            Issue.record("expected an error")
        } catch {
            guard case .inaccessible = error else { Issue.record("wrong error \(error)"); return }
        }
        #expect(FileManager.default.fileExists(atPath: store.fileURL.path), "not moved aside")
        await #expect(throws: LocalStoreError.self) { try await store.save(AppSnapshot()) }
    }

    @Test func olderFilesWithMissingFieldsStillLoad() async throws {
        let folder = directory()
        let store = LocalStore(directory: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"isSetupComplete":true,"settings":{"countdownSeconds":30}}"#.utf8).write(to: store.fileURL)
        let snapshot = try await store.load()
        #expect(snapshot?.isSetupComplete == true)
        #expect(snapshot?.settings == AppSettings(countdownSeconds: 30))
    }
}

@Suite struct Setup {
    @Test func firstSignInLateCloudRestoreIsNotOverwrittenByUntouchedSetupDraft() {
        // Setup appeared before the restore: it was filled from an empty phone.
        let empty = SetupDraft(name: "Alex")
        var draft = empty
        draft.allergies = ["Peanuts"] // the one thing the person touched
        let restored = SetupDraft(name: "Alex Rivera", birthDate: BirthDate(day: 2, month: 9, year: 1991),
                                  bloodType: .aPositive, conditions: ["Asthma"], medications: ["Inhaler"])
        let next = draft.adopting(restored, since: empty)
        #expect(next == SetupDraft(name: "Alex Rivera", birthDate: restored.birthDate, bloodType: .aPositive,
                                   conditions: ["Asthma"], allergies: ["Peanuts"], medications: ["Inhaler"]))
        // Leaving the wizard writes only what was edited, never the untouched first values.
        #expect(!empty.changesYou(since: empty) && !empty.changesMedical(since: empty))
        #expect(!next.changesYou(since: restored) && next.changesMedical(since: restored))
        #expect(SetupDraft().adopting(restored, since: nil) == restored)
    }
}
