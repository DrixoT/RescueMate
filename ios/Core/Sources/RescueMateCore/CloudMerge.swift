import Foundation

/// What cloud sync moves: the Firestore documents shared with the Android app.
public struct CloudRecord: Equatable, Sendable {
    public var user: UserProfile?
    public var medical: MedicalProfile?
    public var contacts: [EmergencyContact]

    public init(user: UserProfile? = nil, medical: MedicalProfile? = nil, contacts: [EmergencyContact] = []) {
        self.user = user
        self.medical = medical
        self.contacts = contacts
    }
}

extension AppSnapshot {
    /// The synced part of the snapshot. An empty medical profile counts as none.
    public var cloudRecord: CloudRecord {
        get { CloudRecord(user: user, medical: medical.isEmpty ? nil : medical, contacts: contacts) }
        set {
            user = newValue.user
            medical = newValue.medical ?? MedicalProfile()
            contacts = newValue.contacts.renumbered()
        }
    }
}

extension MedicalProfile {
    /// Every Firestore field the app writes on `medical_info/default`. The upload replaces exactly these, so a
    /// field cleared here (the encoder omits it) is deleted there, while fields only Android writes survive.
    /// `uploadFields(encoded:deleting:)` builds that write.
    public static let syncedFields = [
        "userId", "dateOfBirth", "bloodType", "knownConditions", "currentMedications", "allergies",
        "baselineHeartRate", "baselineBloodPressure", "emergencyNotes", "preferredHospital", "doctorName",
        "doctorPhone", "insuranceInfo", "dnrStatus", "organDonor",
    ]

    /// The merged write for an encoded profile: every synced field is present, the ones the encoder left out
    /// (cleared, `nil`) as Firestore's delete marker `deleting`. A field mask would refuse such absent fields
    /// with an exception Swift cannot catch, so the upload merges these instead.
    public static func uploadFields(encoded: [String: Any], deleting: Any) -> [String: Any] {
        var fields = encoded
        for field in syncedFields where fields[field] == nil { fields[field] = deleting }
        return fields
    }

    /// Nothing filled in (the account id and the default resting heart rate do not count).
    public var isEmpty: Bool {
        var blank = MedicalProfile()
        blank.userID = userID
        blank.baselineHeartRate = baselineHeartRate
        return self == blank
    }
}

/// Last write wins per document; the phone in hand never loses its circle to an empty server copy.
public enum CloudMerge {
    /// What the device keeps after a download, and whether the server needs the result.
    ///
    /// - `isFirstSync`: this phone has not synced this account before. Local and server copies are merged:
    ///   nothing on either side is dropped.
    /// - `hasLocalChanges`: edits on this phone have not reached the server since the last sync. They are
    ///   the latest write, so they win.
    /// - Otherwise the server copy is the latest write and wins, except that a document the server lacks
    ///   (or an empty circle) never removes the local one.
    public static func reconcile(local: CloudRecord, remote: CloudRecord, isFirstSync: Bool,
                                 hasLocalChanges: Bool) -> (record: CloudRecord, upload: Bool) {
        let record: CloudRecord
        if isFirstSync {
            record = CloudRecord(user: newer(local.user, remote.user),
                                 medical: local.medical ?? remote.medical,
                                 contacts: union(local.contacts, remote.contacts))
        } else if hasLocalChanges {
            record = local
        } else {
            record = CloudRecord(user: remote.user ?? local.user, medical: remote.medical ?? local.medical,
                                 contacts: remote.contacts.isEmpty ? local.contacts : remote.contacts)
        }
        let merged = CloudRecord(user: record.user, medical: record.medical, contacts: record.contacts.renumbered())
        return (merged, merged != CloudRecord(user: remote.user, medical: remote.medical,
                                              contacts: remote.contacts.renumbered()))
    }

    /// The profile edited last; the local one on a tie or when neither says.
    static func newer(_ local: UserProfile?, _ remote: UserProfile?) -> UserProfile? {
        guard let local, !local.name.isEmpty else { return remote ?? local }
        guard let remote else { return local }
        return (remote.updatedAt ?? .distantPast) > (local.updatedAt ?? .distantPast) ? remote : local
    }

    /// Keep local contact details and order. Restore a backed-up link only for the same phone number.
    static func union(_ local: [EmergencyContact], _ remote: [EmergencyContact]) -> [EmergencyContact] {
        let ids = Set(local.map(\.id))
        let phones = Set(local.map { (try? Validation.phone($0.phone)) ?? $0.phone })
        let remote = remote.sorted { $0.priority < $1.priority }
        let restored = local.map { contact in
            guard contact.linkedUID == nil, let phone = try? Validation.phone(contact.phone) else { return contact }
            var contact = contact
            contact.linkedUID = remote.lazy.filter { (try? Validation.phone($0.phone)) == phone }
                .compactMap(\.linkedUID).first(where: ArmPayload.Contact.acceptsUID)
            return contact
        }
        let extra = remote.filter { !ids.contains($0.id) && !phones.contains((try? Validation.phone($0.phone)) ?? $0.phone) }
        return restored + extra
    }
}
