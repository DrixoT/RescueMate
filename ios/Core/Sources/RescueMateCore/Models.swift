import Foundation

// The documents below are shared with the Android app through Firestore (`FirestoreRepository.kt`):
//   users/{uid}                        -> UserProfile
//   users/{uid}/medical_info/default   -> MedicalProfile
//   users/{uid}/contacts/{id}          -> EmergencyContact
//   users/{uid}/logs/{id}              -> InteractionLog
// Decoding is lenient field by field, the way Android reads them: a missing or mistyped field takes its
// default instead of failing the whole document, so a contact never loses its other fields (Android V2).
// Dates are epoch milliseconds on the wire, as Android writes them.

/// A point on Earth with its horizontal accuracy in metres. There is no "unknown" coordinate:
/// an unknown location is `nil`, never (0, 0).
public struct Coordinate: Codable, Sendable, Equatable {
    public var latitude: Double
    public var longitude: Double
    public var accuracy: Double
    public var timestamp: Date

    public init(latitude: Double, longitude: Double, accuracy: Double, timestamp: Date) {
        self.latitude = latitude
        self.longitude = longitude
        self.accuracy = accuracy
        self.timestamp = timestamp
    }

    /// The bound the live location service applies: an older fix is not sent with an alert.
    public static let maximumAge: TimeInterval = 30

    /// Recent enough to tell someone where the person is now.
    public func isFresh(at now: Date) -> Bool {
        (0...Self.maximumAge).contains(now.timeIntervalSince(timestamp))
    }
}

public enum TriggerKind: String, Codable, Sendable, CaseIterable {
    case manualSOS
    case fallDetected
    case abnormalHeartRate
    /// An alert received from someone else in the circle. It never starts the user's own countdown.
    case incoming
}

public enum AssistantMode: String, Codable, Sendable {
    case online = "ONLINE"
    case onDevice = "OFFLINE"
}

public enum BloodType: String, Codable, Sendable, CaseIterable {
    case aPositive = "A+", aNegative = "A-"
    case bPositive = "B+", bNegative = "B-"
    case abPositive = "AB+", abNegative = "AB-"
    case oPositive = "O+", oNegative = "O-"
}

/// A calendar date with no time zone, stored the way Android's setup wizard writes it: "dd/MM/yyyy".
public struct BirthDate: Codable, Sendable, Equatable {
    public var day: Int
    public var month: Int
    public var year: Int

    public init(day: Int, month: Int, year: Int) {
        self.day = day
        self.month = month
        self.year = year
    }

    public init?(_ text: String) {
        let parts = text.split(separator: "/").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        self.init(day: parts[0], month: parts[1], year: parts[2])
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let components = DateComponents(year: year, month: month, day: day)
        guard components.isValidDate(in: calendar) else { return nil }
    }

    public var text: String { String(format: "%02d/%02d/%04d", day, month, year) }

    public init(from decoder: any Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let date = BirthDate(text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not dd/MM/yyyy: \(text)"))
        }
        self = date
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(text)
    }
}

/// `users/{uid}`. Swift `photoURL` is Android `photoUrl`; `updatedAt` is epoch ms.
public struct UserProfile: Codable, Sendable, Equatable {
    public var name: String
    public var dateOfBirth: BirthDate?
    public var gender: String?
    /// E.164.
    public var phone: String?
    public var photoURL: URL?
    public var updatedAt: Date?

    public init(name: String, dateOfBirth: BirthDate? = nil, gender: String? = nil, phone: String? = nil,
                photoURL: URL? = nil, updatedAt: Date? = nil) {
        self.name = name
        self.dateOfBirth = dateOfBirth
        self.gender = gender
        self.phone = phone
        self.photoURL = photoURL
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case name, dateOfBirth, gender, phone, updatedAt
        case photoURL = "photoUrl"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = c.lenient(.name, "")
        dateOfBirth = c.lenient(.dateOfBirth, nil)
        gender = c.lenient(.gender, nil)
        phone = c.lenient(.phone, nil)
        photoURL = c.lenient(.photoURL, nil)
        updatedAt = c.millis(.updatedAt)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(dateOfBirth, forKey: .dateOfBirth)
        try c.encodeIfPresent(gender, forKey: .gender)
        try c.encodeIfPresent(phone, forKey: .phone)
        try c.encodeIfPresent(photoURL, forKey: .photoURL)
        try c.encodeMillis(updatedAt, forKey: .updatedAt)
    }
}

/// One entry of `MedicalProfile.medications`. Swift `isCritical` is Android `criticalMedication`.
public struct Medication: Codable, Sendable, Equatable, Hashable {
    public var name: String
    public var dosage: String
    public var frequency: String
    public var affectsHeartRate: Bool
    public var isCritical: Bool

    public init(name: String, dosage: String = "", frequency: String = "", affectsHeartRate: Bool = false,
                isCritical: Bool = false) {
        self.name = name
        self.dosage = dosage
        self.frequency = frequency
        self.affectsHeartRate = affectsHeartRate
        self.isCritical = isCritical
    }

    enum CodingKeys: String, CodingKey {
        case name, dosage, frequency, affectsHeartRate
        case isCritical = "criticalMedication"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = c.lenient(.name, "")
        dosage = c.lenient(.dosage, "")
        frequency = c.lenient(.frequency, "")
        affectsHeartRate = c.lenient(.affectsHeartRate, false)
        isCritical = c.lenient(.isCritical, false)
    }
}

/// `users/{uid}/medical_info/default` (Android `MedicalInfo`). Swift names that differ from the document:
/// `conditions` = `knownConditions`, `medications` = `currentMedications`, `isDNR` = `dnrStatus`,
/// `isOrganDonor` = `organDonor`, `userID` = `userId`. An unknown blood type ("Unknown") reads as `nil`.
public struct MedicalProfile: Codable, Sendable, Equatable {
    public var userID: String
    public var dateOfBirth: BirthDate?
    public var bloodType: BloodType?
    public var conditions: [String]
    public var medications: [Medication]
    public var allergies: [String]
    /// Resting heart rate in bpm. Android default 70 (`EmergencyContact.kt` `MedicalInfo.baselineHeartRate`).
    public var baselineHeartRate: Int
    public var baselineBloodPressure: String?
    public var emergencyNotes: String?
    public var preferredHospital: String?
    public var doctorName: String?
    public var doctorPhone: String?
    public var insuranceInfo: String?
    public var isDNR: Bool
    public var isOrganDonor: Bool

    public init(userID: String = "", dateOfBirth: BirthDate? = nil, bloodType: BloodType? = nil,
                conditions: [String] = [], medications: [Medication] = [], allergies: [String] = [],
                baselineHeartRate: Int = 70, baselineBloodPressure: String? = nil, emergencyNotes: String? = nil,
                preferredHospital: String? = nil, doctorName: String? = nil, doctorPhone: String? = nil,
                insuranceInfo: String? = nil, isDNR: Bool = false, isOrganDonor: Bool = false) {
        self.userID = userID
        self.dateOfBirth = dateOfBirth
        self.bloodType = bloodType
        self.conditions = conditions
        self.medications = medications
        self.allergies = allergies
        self.baselineHeartRate = baselineHeartRate
        self.baselineBloodPressure = baselineBloodPressure
        self.emergencyNotes = emergencyNotes
        self.preferredHospital = preferredHospital
        self.doctorName = doctorName
        self.doctorPhone = doctorPhone
        self.insuranceInfo = insuranceInfo
        self.isDNR = isDNR
        self.isOrganDonor = isOrganDonor
    }

    enum CodingKeys: String, CodingKey {
        case dateOfBirth, bloodType, allergies, baselineHeartRate, baselineBloodPressure, emergencyNotes
        case preferredHospital, doctorName, doctorPhone, insuranceInfo
        case userID = "userId"
        case conditions = "knownConditions"
        case medications = "currentMedications"
        case isDNR = "dnrStatus"
        case isOrganDonor = "organDonor"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        userID = c.lenient(.userID, "")
        dateOfBirth = c.lenient(.dateOfBirth, nil)
        bloodType = c.lenient(.bloodType, nil)
        conditions = c.lenient(.conditions, [])
        medications = c.lenient(.medications, [])
        allergies = c.lenient(.allergies, [])
        baselineHeartRate = c.lenient(.baselineHeartRate, 70)
        baselineBloodPressure = c.lenient(.baselineBloodPressure, nil)
        emergencyNotes = c.lenient(.emergencyNotes, nil)
        preferredHospital = c.lenient(.preferredHospital, nil)
        doctorName = c.lenient(.doctorName, nil)
        doctorPhone = c.lenient(.doctorPhone, nil)
        insuranceInfo = c.lenient(.insuranceInfo, nil)
        isDNR = c.lenient(.isDNR, false)
        isOrganDonor = c.lenient(.isOrganDonor, false)
    }

    /// The plain-text summary sent with an alert, or `nil` when there is nothing to tell.
    public var summary: String? {
        var lines: [String] = []
        if let bloodType { lines.append("Blood type \(bloodType.rawValue).") }
        if !conditions.isEmpty { lines.append("Conditions: \(conditions.joined(separator: ", ")).") }
        if !allergies.isEmpty { lines.append("Allergies: \(allergies.joined(separator: ", ")).") }
        if !medications.isEmpty { lines.append("Medications: \(medications.map(\.name).joined(separator: ", ")).") }
        if let notes = emergencyNotes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
            lines.append(notes)
        }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }
}

/// `users/{uid}/contacts/{id}`. Swift names that differ from the document: `phone` = `phoneNumber`,
/// `isVerified` = `verified`, `isPrimary` = `primaryContact`, `reach` = `notificationPreference`,
/// `lastContacted` = `lastContactedTimestamp` (epoch ms, 0 = never).
/// The app keeps contacts in an array whose order is the call order; `priority` mirrors it (1 = first).
public struct EmergencyContact: Codable, Sendable, Equatable, Identifiable {
    public enum Reach: String, Codable, Sendable {
        case all = "ALL", voiceAndSMS = "VOICE_SMS", smsOnly = "SMS_ONLY", voiceOnly = "VOICE_ONLY"
    }

    public enum MedicalKnowledge: String, Codable, Sendable {
        case none = "NONE", basic = "BASIC", certified = "CERTIFIED", professional = "MEDICAL_PROFESSIONAL"
    }

    public var id: String
    public var name: String
    /// E.164.
    public var phone: String
    public var relationship: String
    public var priority: Int
    public var isVerified: Bool
    public var email: String?
    public var isPrimary: Bool
    public var reach: Reach
    public var medicalKnowledge: MedicalKnowledge
    public var lastContacted: Date?
    public var responseHistory: [String]
    /// This person's own RescueMate account (document field `linkedUid`), taken only from their scanned
    /// code. A linked contact is also alerted in the app. `nil` for everyone added any other way.
    public var linkedUID: String?

    public init(id: String, name: String, phone: String, relationship: String, priority: Int = 1,
                isVerified: Bool = false, email: String? = nil, isPrimary: Bool = false, reach: Reach = .all,
                medicalKnowledge: MedicalKnowledge = .basic, lastContacted: Date? = nil,
                responseHistory: [String] = [], linkedUID: String? = nil) {
        self.id = id
        self.name = name
        self.phone = phone
        self.relationship = relationship
        self.priority = priority
        self.isVerified = isVerified
        self.email = email
        self.isPrimary = isPrimary
        self.reach = reach
        self.medicalKnowledge = medicalKnowledge
        self.lastContacted = lastContacted
        self.responseHistory = responseHistory
        self.linkedUID = linkedUID
    }

    enum CodingKeys: String, CodingKey {
        case id, name, relationship, priority, email, medicalKnowledge, responseHistory
        case linkedUID = "linkedUid"
        case phone = "phoneNumber"
        case isVerified = "verified"
        case isPrimary = "primaryContact"
        case reach = "notificationPreference"
        case lastContacted = "lastContactedTimestamp"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Android falls back to the document id; a document without one is rejected rather than renamed.
        id = try c.decode(String.self, forKey: .id)
        name = c.lenient(.name, "")
        phone = c.lenient(.phone, "")
        relationship = c.lenient(.relationship, "")
        priority = c.lenient(.priority, 1)
        isVerified = c.lenient(.isVerified, false)
        email = c.lenient(.email, nil)
        isPrimary = c.lenient(.isPrimary, false)
        reach = c.lenient(.reach, .all)
        medicalKnowledge = c.lenient(.medicalKnowledge, .basic)
        lastContacted = c.millis(.lastContacted)
        responseHistory = c.lenient(.responseHistory, [])
        linkedUID = c.lenient(.linkedUID, nil)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(phone, forKey: .phone)
        try c.encode(relationship, forKey: .relationship)
        try c.encode(priority, forKey: .priority)
        try c.encode(isVerified, forKey: .isVerified)
        try c.encodeIfPresent(email, forKey: .email)
        try c.encode(isPrimary, forKey: .isPrimary)
        try c.encode(reach, forKey: .reach)
        try c.encode(medicalKnowledge, forKey: .medicalKnowledge)
        try c.encode(lastContacted.map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) } ?? 0,
                     forKey: .lastContacted)
        try c.encode(responseHistory, forKey: .responseHistory)
        try c.encodeIfPresent(linkedUID, forKey: .linkedUID)
    }
}

extension Array where Element == EmergencyContact {
    /// Rewrites `priority` from array order, which is the call order.
    public func renumbered() -> [EmergencyContact] {
        enumerated().map { index, contact in
            var contact = contact
            contact.priority = index + 1
            return contact
        }
    }
}

/// `users/{uid}/logs/{id}`: one assistant conversation. `mode` is Android `type` ("ONLINE" / "OFFLINE"),
/// `userID` is `userId`, `timestamp` is epoch ms.
public struct InteractionLog: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var userID: String
    public var timestamp: Date
    public var summary: String
    public var transcript: String
    public var mode: AssistantMode

    public init(id: String, userID: String, timestamp: Date, summary: String, transcript: String, mode: AssistantMode) {
        self.id = id
        self.userID = userID
        self.timestamp = timestamp
        self.summary = summary
        self.transcript = transcript
        self.mode = mode
    }

    enum CodingKeys: String, CodingKey {
        case id, timestamp, summary, transcript
        case userID = "userId"
        case mode = "type"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        userID = c.lenient(.userID, "")
        timestamp = c.millis(.timestamp) ?? Date(timeIntervalSince1970: 0)
        summary = c.lenient(.summary, "")
        transcript = c.lenient(.transcript, "")
        mode = c.lenient(.mode, .online)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(userID, forKey: .userID)
        try c.encodeMillis(timestamp, forKey: .timestamp)
        try c.encode(summary, forKey: .summary)
        try c.encode(transcript, forKey: .transcript)
        try c.encode(mode, forKey: .mode)
    }
}

/// On-device settings. Not synced.
public struct AppSettings: Codable, Sendable, Equatable {
    public var isProtectionOn: Bool
    public var isFallDetectionOn: Bool
    /// Seconds the user has to say they are OK. Android `PHASE_1_DURATION_MS` = 60 000 (`EmergencyConstants.kt:9`).
    /// Kept within `countdownRange`: the backend refuses a deadline more than 15 minutes ahead.
    public var countdownSeconds: Int {
        didSet { countdownSeconds = Self.clamped(countdownSeconds) }
    }
    public var sharesMedicalDetails: Bool

    public init(isProtectionOn: Bool = true, isFallDetectionOn: Bool = true, countdownSeconds: Int = 60,
                sharesMedicalDetails: Bool = true) {
        self.isProtectionOn = isProtectionOn
        self.isFallDetectionOn = isFallDetectionOn
        self.countdownSeconds = Self.clamped(countdownSeconds)
        self.sharesMedicalDetails = sharesMedicalDetails
    }

    public static let countdownRange = 30...900

    static func clamped(_ seconds: Int) -> Int {
        min(max(seconds, countdownRange.lowerBound), countdownRange.upperBound)
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AppSettings()
        isProtectionOn = c.lenient(.isProtectionOn, defaults.isProtectionOn)
        isFallDetectionOn = c.lenient(.isFallDetectionOn, defaults.isFallDetectionOn)
        countdownSeconds = Self.clamped(c.lenient(.countdownSeconds, defaults.countdownSeconds))
        sharesMedicalDetails = c.lenient(.sharesMedicalDetails, defaults.sharesMedicalDetails)
    }
}

/// The state of one person in the circle during an emergency.
public struct ContactAttempt: Codable, Sendable, Equatable {
    public enum Status: Codable, Sendable, Equatable {
        case queued, calling, reached, texted
        case failed(reason: String)
    }

    public var contactID: String
    public var status: Status
    public var updatedAt: Date
    /// When this person responded (pressed 1 on the alert call or replied to the text), as the server
    /// recorded it. Its own fact beside `status`: the call can still be ringing or have ended. `nil` until then,
    /// and in files from before it was kept.
    public var respondedAt: Date?

    public var hasResponded: Bool { respondedAt != nil }

    public init(contactID: String, status: Status, updatedAt: Date, respondedAt: Date? = nil) {
        self.contactID = contactID
        self.status = status
        self.updatedAt = updatedAt
        self.respondedAt = respondedAt
    }
}

/// One emergency, from its trigger. iOS-only; the backend receives it as an `ArmRequest`.
public struct EmergencyEvent: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var kind: TriggerKind
    public var triggeredAt: Date
    public var location: Coordinate?
    /// The account whose circle and medical details this emergency carries, from the moment it was triggered.
    /// Its calls go out only as that account (`EmergencyAccount`). `nil` in files from before it was kept, and
    /// when no account held this phone's details at the trigger.
    public var ownerUID: String?

    public init(id: String, kind: TriggerKind, triggeredAt: Date, location: Coordinate?, ownerUID: String? = nil) {
        self.id = id
        self.kind = kind
        self.triggeredAt = triggeredAt
        self.location = location
        self.ownerUID = ownerUID
    }
}

public enum EmergencyOutcome: String, Codable, Sendable {
    /// The user said they were OK during the countdown. Nobody was alerted.
    case cancelled
    /// The user marked themselves safe after the circle was alerted. The circle is told.
    case markedSafe
}

/// A finished emergency, kept in history.
public struct EmergencyRecord: Codable, Sendable, Equatable, Identifiable {
    public var event: EmergencyEvent
    public var outcome: EmergencyOutcome
    public var resolvedAt: Date
    public var attempts: [ContactAttempt]

    public var id: String { event.id }

    public init(event: EmergencyEvent, outcome: EmergencyOutcome, resolvedAt: Date, attempts: [ContactAttempt]) {
        self.event = event
        self.outcome = outcome
        self.resolvedAt = resolvedAt
        self.attempts = attempts
    }
}

/// Everything the app keeps on the device, saved as one file by `LocalStore`.
public struct AppSnapshot: Codable, Sendable, Equatable {
    public var hasSeenOnboarding: Bool
    public var isSetupComplete: Bool
    public var user: UserProfile?
    public var medical: MedicalProfile
    public var contacts: [EmergencyContact]
    public var settings: AppSettings
    public var history: [EmergencyRecord]
    public var emergency: EmergencyState
    /// Cancels and all-clears not yet acknowledged by the backend.
    public var outbox: [PendingResolution]
    /// The account whose profile, medical details and circle this phone holds, bound at sign-in whether or
    /// not a sync has succeeded since.
    public var account: String?
    /// The account whose profile, medical details and circle this phone holds and has synced at least once.
    public var syncedAccount: String?
    /// The profile, medical details or circle changed here since the server last acknowledged them.
    public var hasUnsyncedChanges: Bool

    public init(hasSeenOnboarding: Bool = false, isSetupComplete: Bool = false, user: UserProfile? = nil,
                medical: MedicalProfile = MedicalProfile(), contacts: [EmergencyContact] = [],
                settings: AppSettings = AppSettings(), history: [EmergencyRecord] = [],
                emergency: EmergencyState = .idle, outbox: [PendingResolution] = [], account: String? = nil,
                syncedAccount: String? = nil, hasUnsyncedChanges: Bool = false) {
        self.hasSeenOnboarding = hasSeenOnboarding
        self.isSetupComplete = isSetupComplete
        self.user = user
        self.medical = medical
        self.contacts = contacts
        self.settings = settings
        self.history = history
        self.emergency = emergency
        self.outbox = outbox
        self.account = account ?? syncedAccount
        self.syncedAccount = syncedAccount
        self.hasUnsyncedChanges = hasUnsyncedChanges
    }

    /// What `EmergencyMachine` works on.
    public var emergencySnapshot: EmergencySnapshot {
        get { EmergencySnapshot(current: emergency, outbox: outbox) }
        set {
            emergency = newValue.current
            outbox = newValue.outbox
        }
    }

    /// Missing fields take their defaults (older files); a field that is present but unreadable fails the
    /// whole snapshot, so `LocalStore` reports it instead of silently dropping a contact or an emergency.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hasSeenOnboarding = try c.decodeIfPresent(Bool.self, forKey: .hasSeenOnboarding) ?? false
        isSetupComplete = try c.decodeIfPresent(Bool.self, forKey: .isSetupComplete) ?? false
        user = try c.decodeIfPresent(UserProfile.self, forKey: .user)
        medical = try c.decodeIfPresent(MedicalProfile.self, forKey: .medical) ?? MedicalProfile()
        contacts = try c.decodeIfPresent([EmergencyContact].self, forKey: .contacts) ?? []
        settings = try c.decodeIfPresent(AppSettings.self, forKey: .settings) ?? AppSettings()
        history = try c.decodeIfPresent([EmergencyRecord].self, forKey: .history) ?? []
        emergency = try c.decodeIfPresent(EmergencyState.self, forKey: .emergency) ?? .idle
        outbox = try c.decodeIfPresent([PendingResolution].self, forKey: .outbox) ?? []
        syncedAccount = try c.decodeIfPresent(String.self, forKey: .syncedAccount)
        // Older files bound no account; setup stamps the signed-in uid on the medical profile, so details that
        // never synced still name their account.
        account = try c.decodeIfPresent(String.self, forKey: .account) ?? syncedAccount
            ?? (medical.userID.isEmpty ? nil : medical.userID)
        hasUnsyncedChanges = try c.decodeIfPresent(Bool.self, forKey: .hasUnsyncedChanges) ?? false
    }

    public enum SignIn: Equatable, Sendable {
        /// These details are this account's, or nobody's yet: bind them to it and sync.
        case adopt
        /// Another account's details with nothing of theirs left to send: clear them first.
        case replace
        /// Another account's emergency or undelivered cancel or all-clear is still on this phone. It goes out
        /// only as that account, so their details stay, nothing syncs, and this account is not signed in over them.
        case hold
    }

    /// What signing in as `uid` does to the details on this phone. `unfinished` are the emergencies that still
    /// have something to send (`EmergencySnapshot.unfinished`).
    public func signIn(as uid: String, unfinished: [EmergencyEvent]) -> SignIn {
        let holders = Set([account].compactMap { $0 } + unfinished.compactMap(\.ownerUID))
        if holders.isEmpty || holders == [uid] { return .adopt }
        return unfinished.isEmpty ? .replace : .hold
    }

    /// Signed out. Details still here stay bound to their account (a lost session gets them back on signing in
    /// again), but a phone that holds nothing of it is nobody's: no profile, medical details, circle or
    /// unfinished emergency. That covers a sign-in event queued before a sign-out and handled after it.
    public mutating func signedOut(unfinished: [EmergencyEvent]) {
        guard user == nil, medical.isEmpty, contacts.isEmpty, unfinished.isEmpty else { return }
        account = nil
        syncedAccount = nil
    }
}

extension KeyedDecodingContainer {
    /// The value for `key`, or `fallback` when it is missing, null or of another type.
    func lenient<T: Decodable>(_ key: Key, _ fallback: T) -> T {
        (try? decodeIfPresent(T.self, forKey: key)) ?? fallback
    }

    /// An epoch-milliseconds field. 0, missing or mistyped is `nil`.
    func millis(_ key: Key) -> Date? {
        let ms = lenient(key, Int64?.none).map(Double.init) ?? lenient(key, Double?.none)
        guard let ms, ms > 0 else { return nil }
        return Date(timeIntervalSince1970: ms / 1000)
    }
}

extension KeyedEncodingContainer {
    mutating func encodeMillis(_ date: Date?, forKey key: Key) throws {
        guard let date else { return }
        try encode(Int64((date.timeIntervalSince1970 * 1000).rounded()), forKey: key)
    }
}
