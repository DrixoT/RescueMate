import Foundation
import Testing
@testable import RescueMateCore

@Suite struct PayloadContract {
    private let event = EmergencyEvent(id: "3F2504E0-4F89-41D3-9A0C-0305E82C3301", kind: .manualSOS,
                                       triggeredAt: Date(timeIntervalSince1970: 1_000), location: nil)
    private var request: ArmRequest { ArmRequest(event: event, deadline: Date(timeIntervalSince1970: 1_010)) }

    @Test func onlyLanguageAndRegionOfThePhonesLocaleAreSent() {
        #expect(ArmPayload.localeTag(Locale(identifier: "de_DE@calendar=gregorian;hours=h23;measure=metric")) == "de-DE")
        #expect(ArmPayload.localeTag(Locale(identifier: "en_GB")) == "en-GB")
        #expect(ArmPayload.localeTag(Locale(identifier: "fr")) == "fr")
        #expect(ArmPayload.localeTag(Locale(identifier: "")) == "en-US")
        let sent = ArmPayload.localeTag(.current)
        #expect(sent.utf16.count <= 35 && !sent.contains("-u-"), "never what the server would refuse")
    }

    /// `functions/test/fixtures/texts.json`, which the backend's length limits are tested against too.
    @Test func longNamesAndMedicalEntriesAreClippedToTheServersUTF16Limit() throws {
        struct Fixture: Decodable { struct Case: Decodable { var input: String; var limit: Int; var clipped: String }
            var cases: [Case] }
        let url = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../../../functions/test/fixtures/texts.json").standardized
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
        #expect(fixture.cases.count >= 8)
        for item in fixture.cases {
            let sent = try #require(ArmPayload.text(item.input, item.limit))
            #expect(sent.utf16.count <= item.limit, "\(item.limit): \(sent)")
            #expect(sent == item.clipped, "cut on the same character boundary the fixture expects")
        }
    }

    @Test func contactPhonesAreSentInTheFormTheServerReads() throws {
        let circle = [
            EmergencyContact(id: "a", name: "Ana", phone: "+1 (415) 555-2671", relationship: "Sister"), // as Android saves it
            EmergencyContact(id: "b", name: "Ben", phone: "0044 20 7946 0958", relationship: "Brother"),
            EmergencyContact(id: "c", name: "Cy", phone: "415-555-0101", relationship: "Friend"), // no country code
            EmergencyContact(id: "d", name: "Di", phone: "+14155552671", relationship: "Twin"), // Ana's, once normalised
            EmergencyContact(id: "e", name: "Ed", phone: String(repeating: "1", count: 40), relationship: "x"),
        ]
        let payload = try #require(ArmPayload(request, senderName: "Alex", circle: circle, medical: nil, locale: "en-US"))
        #expect(payload.contacts.map(\.phone) == ["+14155552671", "+442079460958", "415-555-0101"],
                "normalised when possible; kept as typed otherwise, so the server records that contact's failure")
        #expect(payload.contacts.allSatisfy { $0.phone.utf16.count <= 32 }, "never a phone that refuses the whole arm")
    }

    @Test func anAppCheckRefusalWithACachedTokenIsTransientOnlyForTheAlarm() {
        #expect(Refusal.appCheckIsTransient(for: "armEmergency"))
        #expect(Refusal.appCheckIsTransient(for: "alertNow"))
        #expect(!Refusal.appCheckIsTransient(for: "deleteMyData"))
        #expect(!Refusal.appCheckIsTransient(for: "registerDevice"))
    }
}
