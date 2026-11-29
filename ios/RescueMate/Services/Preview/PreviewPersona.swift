import Foundation
import RescueMateCore

/// The sample person behind previews, UI tests, screenshots and `-demo`. Phone numbers are in the
/// 555-0100...0199 range reserved for fiction.
enum PreviewPersona {
    static let authUser = AuthUser(id: "preview-alex", email: "alex@example.com", name: "Alex Rivera")

    static let user = UserProfile(name: "Alex Rivera", dateOfBirth: BirthDate(day: 2, month: 9, year: 1991),
                                  phone: "+14155550100")

    static let medical = MedicalProfile(
        userID: authUser.id,
        dateOfBirth: user.dateOfBirth,
        bloodType: .oPositive,
        conditions: ["Asthma"],
        medications: [Medication(name: "Albuterol", dosage: "90 mcg", frequency: "As needed", isCritical: true)],
        allergies: ["Penicillin"],
        baselineHeartRate: 64,
        emergencyNotes: "Inhaler in my left jacket pocket."
    )

    /// Maya's own account: her contact is linked to it, and the demo's incoming alert comes from it.
    static let mayaAccountID = "preview-maya-account"

    static let contacts = [
        EmergencyContact(id: "preview-maya", name: "Maya Rivera", phone: "+14155550101", relationship: "Sister",
                         isVerified: true, isPrimary: true, linkedUID: mayaAccountID),
        EmergencyContact(id: "preview-sam", name: "Sam Okafor", phone: "+14155550102", relationship: "Partner",
                         isVerified: true),
        EmergencyContact(id: "preview-jordan", name: "Jordan Lee", phone: "+14155550103", relationship: "Friend"),
    ].renumbered()

    /// The Ferry Building, San Francisco.
    static func location(at date: Date = .now) -> Coordinate {
        Coordinate(latitude: 37.79552, longitude: -122.39374, accuracy: 6, timestamp: date)
    }

    static let snapshot = AppSnapshot(hasSeenOnboarding: true, isSetupComplete: true, user: user, medical: medical,
                                      contacts: contacts)

    static func incomingAlert(at date: Date = .now) -> IncomingAlert {
        IncomingAlert(id: "preview-incoming", ownerUID: mayaAccountID, senderName: "Maya Rivera", kind: .fallDetected,
                      location: Coordinate(latitude: 37.80258, longitude: -122.40576, accuracy: 9, timestamp: date),
                      receivedAt: date,
                      medical: IncomingMedical(bloodType: "O+", conditions: ["Type 1 diabetes"],
                                               medications: ["Insulin"], allergies: ["Penicillin"]))
    }
}
