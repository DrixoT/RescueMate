import Foundation
import Testing
import RescueMateCore
@testable import RescueMate

@MainActor
@Suite struct Account {
    @Test func signOutLeavesNothingOfThePersonOnThePhone() async throws {
        let model = AppModel(env: .preview())
        await model.start()
        #expect(!model.data.contacts.isEmpty)
        try await model.signOut()
        #expect(model.data.user == nil)
        #expect(model.data.contacts.isEmpty)
        #expect(model.data.medical.isEmpty)
        #expect(model.data.syncedAccount == nil)
        #expect(model.data.account == nil)
        #expect(model.data.hasSeenOnboarding)
    }

    @Test func aFixOlderThanTheBoundIsNotSentWithAnAlert() {
        let now = Date()
        let old = Coordinate(latitude: 1, longitude: 1, accuracy: 5, timestamp: now.addingTimeInterval(-60))
        #expect(!old.isFresh(at: now))
    }
}
