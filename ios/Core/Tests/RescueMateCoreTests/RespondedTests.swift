import Foundation
import Testing
@testable import RescueMateCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

@Suite struct Responded {
    private let phones = ["+14155552671", "+14155550101", "+14155550102"]
    private let circle = [EmergencyContact(id: "a", name: "Ana", phone: "+14155552671", relationship: "Sister"),
                          EmergencyContact(id: "b", name: "Ben", phone: "+14155550101", relationship: "Brother"),
                          EmergencyContact(id: "c", name: "Cy", phone: "+14155550102", relationship: "Friend")]

    @Test func theServersFirstResponseIsCarriedPerContactApartFromTheCallsState() throws {
        let attempts = [
            RemoteAttempt(contactIndex: 0, channel: "call", purpose: "alert", status: "noAnswer", updatedAt: t0, failureReason: nil),
            RemoteAttempt(contactIndex: 1, channel: "call", purpose: "alert", status: "calling", updatedAt: t0, failureReason: nil),
            try #require(RemoteAttempt(["contactIndex": 2, "channel": "sms", "purpose": "alert", "status": "queued",
                                        "earlierEvidence": ["status": "reached", "at": t0.addingTimeInterval(30)]])),
        ]
        let response = EmergencyProgress.FirstResponse(contactIndex: 1, at: t0.addingTimeInterval(20))
        let progress = try #require(EmergencyProgress.attempts(
            status: "alerting", armedPhones: phones, circle: circle, attempts: attempts, failureReason: nil,
            firstResponse: response, at: t0))
        #expect(progress[0].respondedAt == nil, "a call that ended is not a response")
        #expect(progress[1].respondedAt == t0.addingTimeInterval(20), "the server's first response, with its time")
        #expect(progress[1].status == .calling, "responding is its own fact, beside the call's state")
        #expect(progress[2].respondedAt == t0.addingTimeInterval(30), "a held response still counts as a response")
        #expect(progress[2].hasResponded && !progress[0].hasResponded)
    }

    @Test func aReachedAttemptIsAResponseAtItsTime() throws {
        let attempts = [RemoteAttempt(contactIndex: 0, channel: "sms", purpose: "alert", status: "reached",
                                      updatedAt: t0.addingTimeInterval(5), failureReason: nil)]
        let progress = try #require(EmergencyProgress.attempts(
            status: "alerting", armedPhones: [phones[0]], circle: circle, attempts: attempts, failureReason: nil, at: t0))
        #expect(progress[0].respondedAt == t0.addingTimeInterval(5))
    }

    @Test func anOlderSavedAttemptDecodesWithNoResponse() throws {
        let saved = #"{"contactID":"a","status":{"queued":{}},"updatedAt":0}"#
        let attempt = try JSONDecoder().decode(ContactAttempt.self, from: Data(saved.utf8))
        #expect(attempt.respondedAt == nil)
    }
}

@Suite struct DeadlineNotice {
    private let event = EmergencyEvent(id: "e1", kind: .fallDetected, triggeredAt: t0, location: nil, ownerUID: "u")
    private let attempt = ContactAttempt(contactID: "a", status: .queued, updatedAt: t0)

    @Test func theScheduledNotificationNeverClaimsAnAlertOrACircle() {
        let notice = EmergencyNotice.countdownEnded
        #expect(!notice.title.localizedCaseInsensitiveContains("circle") && !notice.body.localizedCaseInsensitiveContains("circle"))
        #expect(!notice.title.localizedCaseInsensitiveContains("alerting"))
    }

    @Test func itChangesOnlyOnceTheServerConfirmedOrTheDirectCallIsOffered() {
        // Nobody in the circle: never an update about a circle.
        #expect(EmergencyState.alerting(event, attempts: [], since: t0, remote: .noCircle).notice == nil)
        // The server holds the alert but the dispatcher has reported nothing yet: stays as scheduled.
        #expect(EmergencyState.alerting(event, attempts: [], since: t0, remote: .confirmed).notice == nil)
        // The dispatcher is working through the circle.
        #expect(EmergencyState.alerting(event, attempts: [attempt], since: t0, remote: .confirmed).notice == .circleBeingAlerted)
        // Not confirmed, failing, or the server reached nobody: the direct call is offered, and the notice says so.
        for remote: RemoteStatus in [.pending, .failing(attempts: 2, reason: "offline"),
                                     .refused(Refusal(code: "rate-limited", message: "x"))] {
            #expect(EmergencyState.alerting(event, attempts: [], since: t0, remote: remote).notice == .callThemYourself)
        }
        let failed = ContactAttempt(contactID: "a", status: .failed(reason: "x"), updatedAt: t0)
        #expect(EmergencyState.alerting(event, attempts: [failed], since: t0, remote: .confirmed).notice == .callThemYourself)
        // Countdown and resolved: nothing to update.
        #expect(EmergencyState.countdown(event, deadline: t0, remote: .confirmed).notice == nil)
        for notice in [EmergencyNotice.circleBeingAlerted, .callThemYourself] { #expect(!notice.body.isEmpty) }
    }
}
