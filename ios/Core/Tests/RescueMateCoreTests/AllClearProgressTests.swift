import Testing
@testable import RescueMateCore

struct AllClearProgressTests {
    private let circle = [
        EmergencyContact(id: "maya", name: "Maya", phone: "+15555550101", relationship: "Sister"),
        EmergencyContact(id: "sam", name: "Sam", phone: "+15555550102", relationship: "Partner"),
        EmergencyContact(id: "jordan", name: "Jordan", phone: "+15555550103", relationship: "Friend"),
        EmergencyContact(id: "casey", name: "Casey", phone: "+15555550104", relationship: "Friend"),
    ]

    @Test func mapsEveryClearStatusInArmedOrder() {
        let receipts = AllClearProgress.receipts(
            armedPhones: [circle[2].phone, circle[0].phone, circle[3].phone, circle[1].phone],
            circle: circle,
            attempts: [attempt(3, "delivered"), attempt(1, "queued"), attempt(2, "texted"),
                       attempt(0, "failed", reason: "Number can't receive texts.")]
        )

        #expect(receipts == [
            AllClearReceipt(contactID: "jordan", state: .failed(reason: "Number can't receive texts."), contact: circle[2]),
            AllClearReceipt(contactID: "maya", state: .sending, contact: circle[0]),
            AllClearReceipt(contactID: "casey", state: .sent, contact: circle[3]),
            AllClearReceipt(contactID: "sam", state: .sent, contact: circle[1]),
        ])
    }

    @Test func skipsInvalidIndicesAndAlertAttempts() {
        let receipts = AllClearProgress.receipts(
            armedPhones: circle.map(\.phone), circle: circle,
            attempts: [attempt(-1, "texted"), attempt(4, "texted"),
                       attempt(0, "delivered", purpose: "alert"), attempt(1, "queued")]
        )

        #expect(receipts == [AllClearReceipt(contactID: "sam", state: .sending, contact: circle[1])])
    }

    @Test func noAllClearAttemptsProducesNoReceipts() {
        let phones = circle.map(\.phone)
        #expect(AllClearProgress.receipts(armedPhones: phones, circle: circle, attempts: []).isEmpty)
        #expect(AllClearProgress.receipts(armedPhones: phones, circle: circle,
                                         attempts: [attempt(0, "texted", purpose: "alert")]).isEmpty)
    }

    @Test func preservesAFailedReceiptWhenTheArmedContactIsMissingFromTheCircle() {
        let receipts = AllClearProgress.receipts(
            armedPhones: [circle[2].phone], circle: Array(circle.prefix(2)), attempts: [attempt(0, "failed")]
        )

        #expect(receipts == [AllClearReceipt(contactID: "armed-0", state: .failed(reason: "Couldn't send the text."))])
    }

    @Test func waitsForEligibleRecipientsWhoseTextAttemptHasNotBeenWritten() {
        let phones = circle.map(\.phone)
        let attempts = [attempt(0, "texted"), attempt(1, "delivered", purpose: "alert"),
                        attempt(2, "failed", purpose: "alert")]
        let partial = AllClearProgress(armedPhones: phones, circle: circle, attempts: attempts)
        #expect(partial.awaitsRecipients)
        #expect(partial.receipts.map(\.contactID) == ["maya"])

        let complete = AllClearProgress(armedPhones: phones, circle: circle, attempts: attempts + [attempt(1, "texted")])
        #expect(!complete.awaitsRecipients)
        #expect(complete.receipts.map(\.contactID) == ["maya", "sam"])
    }

    private func attempt(_ index: Int, _ status: String, purpose: String = "allClear",
                         reason: String? = nil) -> RemoteAttempt {
        RemoteAttempt(contactIndex: index, channel: "sms", purpose: purpose, status: status,
                      updatedAt: nil, failureReason: reason)
    }
}

@Suite struct NobodyToTell {
    @Test func noAlertReachedAnyoneOnceTheAttemptsAreKnown() {
        let failed = RemoteAttempt(["contactIndex": 0, "channel": "sms", "purpose": "alert", "status": "failed"])
        let progress = AllClearProgress(armedPhones: ["+14155550101"], circle: [], attempts: [failed].compactMap(\.self))
        #expect(progress.hadNobodyToTell)
        #expect(AllClearProgress(armedPhones: ["+14155550101"], circle: [], attempts: []).hadNobodyToTell)
    }

    @Test func anEmptyListProvesNothingBeforeTheFirstRead() {
        let progress = AllClearProgress(armedPhones: ["+14155550101"], circle: [], attempts: [], attemptsLoaded: false)
        #expect(!progress.hadNobodyToTell)
    }

    @Test func someoneStillWaitingForTheirTextIsNotNobody() {
        let texted = RemoteAttempt(["contactIndex": 0, "channel": "sms", "purpose": "alert", "status": "texted"])
        let progress = AllClearProgress(armedPhones: ["+14155550101"], circle: [], attempts: [texted].compactMap(\.self))
        #expect(progress.awaitsRecipients)
        #expect(!progress.hadNobodyToTell)
    }
}
