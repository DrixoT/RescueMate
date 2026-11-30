import Foundation

// The wire to the alert backend, as `functions/src/contract.ts` defines it: the requests the app sends, how
// it reads a refusal, and how it reads the documents the server writes. Pure, so every rule is tested here.

// MARK: - Refusals

extension Refusal {
    /// The contract's permanent reasons: the same request will never succeed. Any other reason ("unavailable",
    /// "internal", one this build does not know) or none at all is transient: retry with the same id.
    public static let permanentReasons: Set<String> = [
        "unauthenticated", "app-check", "invalid", "not-found", "already-alerting", "already-ended",
        "not-alerted", "too-old", "rate-limited",
    ]

    /// The refusal for a callable error's `details.reason`, or `nil` when the failure is transient.
    /// `message` is the server's, which the contract makes safe to show.
    public init?(reason: String?, message: String?) {
        guard let reason, Self.permanentReasons.contains(reason) else { return nil }
        let text = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.init(code: reason, message: text.isEmpty ? Self.fallbackMessage : text)
    }

    /// The callables an app-check refusal never ends for good, even with a token in hand: the token may just
    /// have gone stale, and an emergency keeps retrying (with a fresh token) while the screen offers the direct call.
    public static func appCheckIsTransient(for callable: String) -> Bool {
        callable == "armEmergency" || callable == "alertNow"
    }

    static let fallbackMessage = "RescueMate couldn't send this alert. Call your circle or emergency services directly."
}

// MARK: - Arm

/// `ArmEmergencyRequest`. Built from what the machine persisted plus the circle and the medical details,
/// shaped to the contract's limits so a long name or a sixth contact never turns an alarm into a refusal.
public struct ArmPayload: Encodable, Equatable, Sendable {
    public struct Location: Encodable, Equatable, Sendable {
        public var latitude: Double
        public var longitude: Double
        public var accuracy: Double?

        public init(latitude: Double, longitude: Double, accuracy: Double?) {
            self.latitude = latitude
            self.longitude = longitude
            self.accuracy = accuracy
        }
    }

    public struct Contact: Encodable, Equatable, Sendable {
        public var name: String
        public var phone: String
        public var relationship: String
        public var uid: String? = nil

        /// Whether the arm callable accepts this account id.
        public static func acceptsUID(_ uid: String) -> Bool {
            // The callable also counts UTF-16 code units and reserves double-underscore document IDs.
            let units = uid.utf16
            guard IncomingEmergency.isUID(uid), units.count <= 128 else { return false }
            let underscores = "__".utf16
            return !(units.count >= 4 && units.starts(with: underscores)
                && units.suffix(2).elementsEqual(underscores))
        }
    }

    public struct Medical: Encodable, Equatable, Sendable {
        public var bloodType: String?
        public var conditions: [String]?
        public var medications: [String]?
        public var allergies: [String]?
    }

    public struct Person: Encodable, Equatable, Sendable {
        public var name: String
        public var medical: Medical?
    }

    public static let maxContacts = 5

    public var id: String
    public var trigger: String
    /// Unix ms. A `Double` because the callable serializer wraps 64-bit integers in an object.
    public var deadline: Double
    public var location: Location?
    public var contacts: [Contact]
    public var person: Person
    public var locale: String
    /// The account it goes out as (`ArmRequest.ownerUID`), which the server checks against the caller's token.
    /// Left out when nobody is known to own it.
    public var ownerUid: String?

    /// `nil` for a trigger the backend does not take (an incoming alert is never armed).
    /// `medical` is `nil` when the person does not share their medical details.
    public init?(_ request: ArmRequest, senderName: String, circle: [EmergencyContact], medical: MedicalProfile?,
                 locale: String) {
        guard let trigger = Self.trigger(request.kind) else { return nil }
        id = request.eventID.lowercased()
        self.trigger = trigger
        deadline = (request.deadline.timeIntervalSince1970 * 1000).rounded()
        location = request.location.map { Location(latitude: $0.latitude, longitude: $0.longitude,
                                                   accuracy: $0.accuracy >= 0 ? $0.accuracy : nil) }
        var phones = Set<String>()
        contacts = circle.compactMap { contact -> Contact? in
            guard let phone = Self.phone(contact.phone), phones.insert(phone).inserted else { return nil }
            let uid = contact.linkedUID.flatMap { Contact.acceptsUID($0) ? $0 : nil }
            return Contact(name: Self.text(contact.name, 100) ?? "Contact", phone: phone,
                           relationship: Self.text(contact.relationship, 80) ?? "Contact", uid: uid)
        }
        contacts = Array(contacts.prefix(Self.maxContacts))
        person = Person(name: Self.text(senderName, 100) ?? "A RescueMate user", medical: medical.flatMap(Self.medical))
        self.locale = locale
        ownerUid = request.ownerUID
    }

    static func trigger(_ kind: TriggerKind) -> String? {
        switch kind {
        case .manualSOS: "sos"
        case .fallDetected: "fall"
        case .abnormalHeartRate: "heartRate"
        case .incoming: nil
        }
    }

    /// Up to four entries of at most 45 characters per list; `nil` when there is nothing to say.
    static func medical(_ profile: MedicalProfile) -> Medical? {
        func list(_ values: [String]) -> [String]? {
            let entries = values.compactMap { text($0, 45) }.prefix(4)
            return entries.isEmpty ? nil : Array(entries)
        }
        let medical = Medical(bloodType: profile.bloodType?.rawValue, conditions: list(profile.conditions),
                              medications: list(profile.medications.map(\.name)), allergies: list(profile.allergies))
        return medical == Medical() ? nil : medical
    }

    /// Trimmed, without control characters, at most `limit` UTF-16 units (the server's own count, so a name
    /// with emoji or combining marks is never refused), cut on a character boundary; `nil` when empty.
    static func text(_ value: String, _ limit: Int) -> String? {
        // Only what the server refuses (control characters and the two noncharacters): a joiner (U+200D) holds
        // an emoji or a Devanagari conjunct together and must stay.
        let cleaned = String(value.unicodeScalars.filter {
            $0.properties.generalCategory != .control && $0.value != 0xFFFE && $0.value != 0xFFFF
        }).trimmingCharacters(in: .whitespacesAndNewlines)
        var clipped = ""
        var units = 0
        for character in cleaned {
            units += character.utf16.count
            guard units <= limit else { break }
            clipped.append(character)
        }
        let result = clipped.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? nil : result
    }

    /// A contact's phone as the server reads it: E.164 when `Validation.phone` can make it so (Android saves
    /// numbers with spaces, brackets or a 00 prefix). One it cannot is sent as saved, so the server records
    /// that contact's own failure; only one the server would refuse the whole alert for is left out (empty,
    /// over its 32 units, or with control characters).
    static func phone(_ saved: String) -> String? {
        if let e164 = try? Validation.phone(saved) { return e164 }
        guard let kept = text(saved, 64), kept.utf16.count <= 32 else { return nil }
        return kept
    }

    /// The phone's language and region (`de-DE`), never its calendar, hour-cycle or unit extensions, which the
    /// server's locale check does not take. `en-US` when the phone has no language.
    public static func localeTag(_ locale: Locale) -> String {
        guard let language = locale.language.languageCode?.identifier, !language.isEmpty else { return "en-US" }
        guard let region = locale.region?.identifier else { return language }
        return "\(language)-\(region)"
    }
}

// MARK: - Later calls

/// The request of every call after the arm (`cancelEmergency`, `alertNow`, `updateEmergencyLocation`,
/// `resolveEmergency`): the emergency and, once known, the account it belongs to. The server refuses an
/// `ownerUid` that is not the caller's verified account as "wrong-account", which is transient: the call waits
/// for that account, like the app's own check before it goes out.
public struct EmergencyCall: Encodable, Equatable, Sendable {
    public var id: String
    public var ownerUid: String?
    public var location: ArmPayload.Location?
    public var outcome: String?

    public init(id: String, owner: String?, location: ArmPayload.Location? = nil) {
        self.id = id.lowercased()
        ownerUid = owner
        self.location = location
    }

    /// Marks the person safe (`resolveEmergency`).
    public static func resolve(id: String, owner: String?) -> Self {
        var call = Self(id: id, owner: owner)
        call.outcome = "safe"
        return call
    }
}

// MARK: - Replies

/// `EmergencyResponse`: the emergency's state on the server after an accepted call.
public struct EmergencyReply: Decodable, Equatable, Sendable {
    public var id: String
    /// "armed", "alerting", "resolved", "cancelled" or "failed".
    public var status: String
    /// The deadline the server holds, Unix ms. Absent from an older server.
    public var deadline: Double?

    public init(id: String, status: String, deadline: Double? = nil) {
        self.id = id
        self.status = status
        self.deadline = deadline
    }
}

extension EmergencyMachine.Input {
    /// What an accepted reply to `call` means for `eventID`, checked against what that callable can answer
    /// (`functions/src/callables.ts`). Each call is a step of the server's machine (armed → alerting →
    /// resolved or failed, armed → cancelled), and a repeat answers with the state it finds:
    /// - `armEmergency`: any state. Cancelled or resolved means it already ended, never that it is armed; failed
    ///   means it alerted and reached nobody. Armed for a later deadline than this arm asked for (a repeat sent
    ///   "now" while the server's clock is still behind) means it is still counting down: retried.
    /// - `alertNow`: alerting, failed, or resolved when it already ended.
    /// - `cancelEmergency`: cancelled. `resolveEmergency`: resolved.
    /// Anything else, or a reply about another emergency, is a transient failure: never success.
    public static func reply(_ reply: EmergencyReply, to call: RemoteCall, eventID: String, armedFor deadline: Date?,
                             at now: Date) -> Self {
        guard reply.id == eventID.lowercased() else { return failed(call, eventID, "The server answered about another emergency.") }
        switch (call, reply.status) {
        case (.arm, "armed") where isLater(reply.deadline, than: deadline):
            return failed(call, eventID, "The server is still counting down.")
        case (.arm, "armed"), (.arm, "alerting"): return .armed(eventID: eventID, deadline: deadline)
        case (.alertNow, "alerting"): return .armed(eventID: eventID)
        case (.arm, "failed"), (.alertNow, "failed"): return .failedRemotely(eventID: eventID, at: now)
        case (.cancel, "cancelled"), (.resolve, "resolved"): return .resolutionDelivered(eventID: eventID, call: call)
        case (.arm, "cancelled"): return .endedRemotely(eventID: eventID, .cancelled, at: now)
        case (.arm, "resolved"), (.alertNow, "resolved"): return .endedRemotely(eventID: eventID, .markedSafe, at: now)
        default: return failed(call, eventID, "The server answered \(reply.status).")
        }
    }

    /// The server's deadline (Unix ms) is after the one the arm was sent with.
    private static func isLater(_ server: Double?, than sent: Date?) -> Bool {
        guard let server, let sent else { return false }
        return server > (sent.timeIntervalSince1970 * 1000).rounded()
    }

    private static func failed(_ call: RemoteCall, _ eventID: String, _ reason: String) -> Self {
        call == .arm ? .armFailed(eventID: eventID, reason: reason) : .dispatchFailed(eventID: eventID, reason: reason, call: call)
    }
}

// MARK: - Progress

/// One `users/{uid}/emergencies/{id}/attempts/{attemptId}` document, as read.
public struct RemoteAttempt: Equatable, Sendable {
    public var contactIndex: Int
    public var channel: String
    public var purpose: String
    public var status: String
    public var updatedAt: Date?
    public var failureReason: String?
    /// When the contact responded on this attempt: its `reached` status (press 1, or a reply), or a response
    /// the server held back as an earlier send's evidence while a newer send was in flight (`earlierEvidence`).
    public var respondedAt: Date?

    public init(contactIndex: Int, channel: String, purpose: String, status: String, updatedAt: Date?,
                failureReason: String?, respondedAt: Date? = nil) {
        self.contactIndex = contactIndex
        self.channel = channel
        self.purpose = purpose
        self.status = status
        self.updatedAt = updatedAt
        self.failureReason = failureReason
        self.respondedAt = respondedAt ?? (status == "reached" ? updatedAt : nil)
    }

    /// Reads a document's fields; `nil` when a required one is missing or mistyped.
    public init?(_ fields: [String: Any]) {
        guard let index = fields["contactIndex"] as? Int, index >= 0,
              let channel = fields["channel"] as? String, let purpose = fields["purpose"] as? String,
              let status = fields["status"] as? String else { return nil }
        let earlier = fields["earlierEvidence"] as? [String: Any]
        let heldResponse = earlier?["status"] as? String == "reached" ? earlier?["at"] as? Date : nil
        self.init(contactIndex: index, channel: channel, purpose: purpose, status: status,
                  updatedAt: fields["updatedAt"] as? Date, failureReason: fields["failureReason"] as? String,
                  respondedAt: heldResponse)
    }
}

public enum EmergencyProgress {
    /// The emergency document's first response: who responded first (`respondingContactIndex`, in arm-time
    /// order) and when (`firstResponseAt`).
    public struct FirstResponse: Equatable, Sendable {
        public var contactIndex: Int
        public var at: Date

        public init(contactIndex: Int, at: Date) {
            self.contactIndex = contactIndex
            self.at = at
        }

        /// From the emergency document's fields; `nil` until someone responded.
        public init?(_ fields: [String: Any]) {
            guard let index = fields["respondingContactIndex"] as? Int, index >= 0,
                  let at = fields["firstResponseAt"] as? Date else { return nil }
            self.init(contactIndex: index, at: at)
        }
    }

    /// What a watched emergency says.
    public enum Update: Equatable, Sendable {
        /// Each armed contact's state (`attempts(status:…)`).
        case attempts([ContactAttempt])
        /// The emergency ended on the server: cancelled, or resolved (`.markedSafe`), here or on another device.
        case ended(EmergencyOutcome)
    }

    /// The update for the emergency document's `status` and its attempts; `nil` while there is nothing to
    /// report. `failed` stays attempts: the screen offers the direct call. `armedPhones` is `nil` until the
    /// arm-time snapshot has been read: only an ending can be reported before then.
    public static func update(status: String, armedPhones: [String]?, circle: [EmergencyContact],
                              attempts: [RemoteAttempt], failureReason: String?, firstResponse: FirstResponse? = nil,
                              at now: Date) -> Update? {
        switch status {
        case "cancelled": .ended(.cancelled)
        case "resolved": .ended(.markedSafe)
        default: armedPhones.flatMap {
            Self.attempts(status: status, armedPhones: $0, circle: circle, attempts: attempts,
                          failureReason: failureReason, firstResponse: firstResponse, at: now)
        }.map(Update.attempts)
        }
    }

    /// Each armed contact's state, in call order, or `nil` while there is nothing to report yet (the
    /// emergency is still armed with no attempt, or it was cancelled).
    ///
    /// - `status`: the emergency document's status.
    /// - `armedPhones`: the phones from the arm-time snapshot (`private/dispatch`), whose order the attempts'
    ///   `contactIndex` refers to. Each is matched to the circle by phone to name the right contact.
    public static func attempts(status: String, armedPhones: [String], circle: [EmergencyContact],
                                attempts: [RemoteAttempt], failureReason: String?,
                                firstResponse: FirstResponse? = nil, at now: Date) -> [ContactAttempt]? {
        let alerts = attempts.filter { $0.purpose == "alert" && armedPhones.indices.contains($0.contactIndex) }
        switch status {
        case "alerting", "resolved", "failed": break
        case "armed" where !alerts.isEmpty: break
        default: return nil
        }
        return armedPhones.enumerated().map { index, phone in
            let mine = alerts.filter { $0.contactIndex == index }
            let best = mine.max { rank($0) < rank($1) }
            var state = best.map(contactStatus) ?? .queued
            if status == "failed", state == .queued || isFailure(state) {
                state = .failed(reason: best?.failureReason ?? failureReason ?? "Couldn't be reached.")
            }
            let id = circle.first { $0.phone == phone }?.id ?? "armed-\(index)"
            let updated = mine.compactMap(\.updatedAt).max() ?? now
            let responses = mine.compactMap(\.respondedAt)
                + (firstResponse?.contactIndex == index ? [firstResponse!.at] : [])
            return ContactAttempt(contactID: id, status: state, updatedAt: updated, respondedAt: responses.min())
        }
    }

    /// Reached beats calling beats texted beats queued beats a failure: a call nobody answered does not
    /// hide that the text went through.
    private static func rank(_ attempt: RemoteAttempt) -> Int {
        switch attempt.status {
        case "reached": 6
        case "calling": 5
        case "texted", "delivered": 4
        case "queued": 3
        case "noAnswer": 2
        default: 1
        }
    }

    private static func contactStatus(_ attempt: RemoteAttempt) -> ContactAttempt.Status {
        switch attempt.status {
        case "reached": .reached
        case "calling": .calling
        case "texted", "delivered": .texted
        case "queued": .queued
        case "noAnswer": .failed(reason: "Didn't answer.")
        default: .failed(reason: attempt.failureReason ?? "Couldn't be reached.")
        }
    }

    private static func isFailure(_ status: ContactAttempt.Status) -> Bool {
        if case .failed = status { true } else { false }
    }
}

// MARK: - Incoming

/// Someone else's emergency, read by path from `users/{ownerUID}/emergencies/{id}` after a push. Every field
/// is checked; the push itself is trusted for nothing but the two ids.
public struct IncomingEmergency: Equatable, Sendable {
    public var ownerUID: String
    public var id: String
    public var senderName: String
    public var kind: TriggerKind
    /// "alerting", "resolved" or "failed": the only states a linked contact may read.
    public var status: String
    /// Its timestamp is the server's time of accepting the fix (`location.at`). From an older server, which
    /// keeps no time per fix, it is the document's `createdAt`, the earliest the fix can have been stored; never
    /// `updatedAt`, which also moves for a contact's response.
    public var location: Coordinate?
    /// When the circle started being alerted; set for every alerting or failed emergency.
    public var alertingAt: Date?

    /// The people who still need to act: alerting, or failed (nobody was reached). Resolved means safe.
    public var needsHelp: Bool { status != "resolved" }

    /// `fields` has Firestore timestamps already turned into `Date`s.
    public init?(ownerUID: String, id: String, fields: [String: Any], viewerUID: String) {
        guard Self.isUID(ownerUID), ownerUID != viewerUID, Self.isEmergencyID(id),
              fields["id"] as? String == id, fields["ownerUid"] as? String == ownerUID,
              let linked = fields["linkedUids"] as? [String], linked.contains(viewerUID),
              let status = fields["status"] as? String, ["alerting", "resolved", "failed"].contains(status),
              let person = fields["person"] as? [String: Any],
              let name = (person["name"] as? String).flatMap({ ArmPayload.text($0, 100) }),
              let kind = (fields["trigger"] as? String).flatMap(Self.kind) else { return nil }
        self.ownerUID = ownerUID
        self.id = id
        senderName = name
        self.kind = kind
        self.status = status
        location = (fields["location"] as? [String: Any]).flatMap {
            Self.coordinate($0, at: $0["at"] as? Date ?? fields["createdAt"] as? Date)
        }
        alertingAt = fields["alertingAt"] as? Date
    }

    public static func isEmergencyID(_ value: String) -> Bool {
        value.wholeMatch(of: /[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}/) != nil
    }

    /// A Firebase uid as the backend accepts one: 1–128 characters, no slash or control character.
    public static func isUID(_ value: String) -> Bool {
        (1...128).contains(value.count) && value != "." && value != ".."
            && !value.unicodeScalars.contains { $0 == "/" || CharacterSet.controlCharacters.contains($0) }
    }

    static func kind(_ trigger: String) -> TriggerKind? {
        switch trigger {
        case "sos": .manualSOS
        case "fall": .fallDetected
        case "heartRate": .abnormalHeartRate
        default: nil
        }
    }

    static func coordinate(_ fields: [String: Any], at date: Date?) -> Coordinate? {
        guard let latitude = fields["latitude"] as? Double, let longitude = fields["longitude"] as? Double,
              latitude.isFinite, longitude.isFinite, abs(latitude) <= 90, abs(longitude) <= 180,
              latitude != 0 || longitude != 0, let date else { return nil }
        let accuracy = (fields["accuracy"] as? Double).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil } ?? -1
        return Coordinate(latitude: latitude, longitude: longitude, accuracy: accuracy, timestamp: date)
    }
}

/// The medical details someone shared with their alert (`users/{uid}/emergencies/{id}/shared/medical`), as a
/// linked contact reads them while it is alerting.
public struct IncomingMedical: Equatable, Sendable {
    public var bloodType: String?
    public var conditions: [String]
    public var medications: [String]
    public var allergies: [String]

    /// What the server promises and nothing more: a blood type of at most 12 characters, lists of at most four
    /// entries of at most 45. A longer value is dropped, never cut short (half a drug name misleads); a
    /// wrong-typed field is dropped. `nil` when nothing is left.
    public init?(fields: [String: Any]) {
        func text(_ value: Any?, _ limit: Int) -> String? {
            (value as? String).flatMap { ArmPayload.text($0, limit + 1) }.flatMap { $0.count > limit ? nil : $0 }
        }
        func list(_ key: String) -> [String] {
            Array(((fields[key] as? [Any]) ?? []).compactMap { text($0, 45) }.prefix(4))
        }
        bloodType = text(fields["bloodType"], 12)
        conditions = list("conditions")
        medications = list("medications")
        allergies = list("allergies")
        if bloodType == nil, conditions.isEmpty, medications.isEmpty, allergies.isEmpty { return nil }
    }

    public init(bloodType: String? = nil, conditions: [String] = [], medications: [String] = [],
                allergies: [String] = []) {
        self.bloodType = bloodType
        self.conditions = conditions
        self.medications = medications
        self.allergies = allergies
    }
}
