import FirebaseFirestore
import Foundation
import RescueMateCore

/// The profile, medical details and circle at the paths and field names the Android app uses:
/// `users/{uid}`, `users/{uid}/medical_info/default`, `users/{uid}/contacts/{id}`. Each document written
/// carries `syncedAt`, the server's time of the write.
struct FirebaseCloudSync: CloudSync {
    func download() async throws -> CloudRecord {
        let uid = try FirebaseCloud.uid()
        let db = Firestore.firestore()
        let user = try await db.document("users/\(uid)").getDocument(source: .server).data()
        let medical = try await db.document("users/\(uid)/medical_info/default").getDocument(source: .server).data()
        let contacts = try await db.collection("users/\(uid)/contacts").getDocuments(source: .server).documents
        return CloudRecord(
            user: try user.flatMap { try FirebaseCloud.decode(UserProfile.self, from: $0) },
            medical: try medical.flatMap { try FirebaseCloud.decode(MedicalProfile.self, from: $0) }
                .flatMap { $0.isEmpty ? nil : $0 },
            // A document the Core decoder rejects (no id) is skipped rather than failing the whole circle.
            contacts: contacts.compactMap { try? FirebaseCloud.decode(EmergencyContact.self, from: $0.data()) }
                .sorted { $0.priority < $1.priority }
        )
    }

    func upload(_ record: CloudRecord) async throws {
        let uid = try FirebaseCloud.uid()
        let db = Firestore.firestore()
        let contacts = db.collection("users/\(uid)/contacts")
        let existing = try await contacts.getDocuments(source: .server).documents.map(\.documentID)
        let keep = Set(record.contacts.map(\.id))
        let synced: [String: Any] = ["syncedAt": FieldValue.serverTimestamp()]

        let batch = db.batch()
        // Merged, so fields Android keeps on these documents and this app does not model survive.
        if let user = record.user {
            batch.setData(try FirebaseCloud.fields(user).merging(synced) { $1 }, forDocument: db.document("users/\(uid)"),
                          merge: true)
        }
        if var medical = record.medical {
            medical.userID = uid
            batch.setData(try FirebaseCloud.fields(medical).merging(synced) { $1 },
                          forDocument: db.document("users/\(uid)/medical_info/default"), merge: true)
        }
        for contact in record.contacts {
            batch.setData(try FirebaseCloud.fields(contact).merging(synced) { $1 }, forDocument: contacts.document(contact.id))
        }
        for id in existing where !keep.contains(id) { batch.deleteDocument(contacts.document(id)) }
        try await batch.commit()
    }
}
