import Foundation
import Testing
@testable import RescueMateCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private let machine = EmergencyMachine(countdown: 60)
private let deadline = t0.addingTimeInterval(60)
private func after(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

private typealias Effect = EmergencyMachine.Effect
private typealias Input = EmergencyMachine.Input

/// Runs `inputs` from `snapshot`, returning the final snapshot and every effect except persists and logs.
private func run(_ snapshot: EmergencySnapshot, _ inputs: Input...) -> (EmergencySnapshot, [Effect]) {
    var snapshot = snapshot
    var effects: [Effect] = []
    for input in inputs {
        let result = machine.reduce(snapshot, input)
        snapshot = result.snapshot
        effects += result.effects.filter {
            switch $0 {
            case .log, .persist: false
            default: true
            }
        }
    }
    return (snapshot, effects)
}

private func sendsAnything(_ effects: [Effect]) -> Bool {
    effects.contains {
        switch $0 {
        case .arm, .cancelRemote, .alertNowRemote, .resolveRemote, .retryDispatch: true
        default: false
        }
    }
}

private let alreadyAlerting = Refusal(code: Refusal.alreadyAlerting, message: "Already alerting.")

@Suite struct AccountBinding {
    @Test func authReplacementDuringPendingEmergencyNeverRearmsOrSyncsUnderAnotherUID() throws {
        // A signed in and finished setup but never completed a sync: an older file names A only on the
        // medical profile; a current one binds A at sign-in.
        let oldFile = Data(#"{"hasSeenOnboarding":true,"isSetupComplete":true,"medical":{"userId":"uid-a"}}"#.utf8)
        let neverSyncedOld = try JSONDecoder().decode(AppSnapshot.self, from: oldFile)
        #expect(neverSyncedOld.syncedAccount == nil)
        #expect(neverSyncedOld.account == "uid-a")
        var data = AppSnapshot(hasSeenOnboarding: true, isSetupComplete: true, account: "uid-a")
        #expect(data.syncedAccount == nil)

        // A's emergency is bound to A at the trigger and every call for it is to go out as A.
        let trigger = Input.trigger(.fallDetected, id: "e1", at: t0, location: nil, hasCircle: true, owner: data.account)
        var (snapshot, effects) = run(EmergencySnapshot(), trigger)
        let event = try #require(snapshot.current.event)
        #expect(event.ownerUID == "uid-a")
        #expect(effects.contains(.arm(ArmRequest(event: event, deadline: deadline))))
        #expect(ArmRequest(event: event, deadline: deadline).ownerUID == "uid-a")

        // A's session goes and B signs in: none of A's work may go out as B, a retry included.
        let sender = EmergencyAccount.sender(owner: event.ownerUID, holder: "uid-b")
        #expect(sender == "uid-a")
        #expect(!EmergencyAccount.maySend(as: sender, signedIn: "uid-b"))
        #expect(!EmergencyAccount.maySend(as: sender, signedIn: nil))
        #expect(EmergencyAccount.maySend(as: sender, signedIn: "uid-a"))
        #expect(!EmergencyAccount.maySend(as: nil, signedIn: "uid-b"))

        // B's sign-in keeps A's details and emergency on the phone and syncs nothing, for the current file and
        // the never-synced older one alike; A coming back picks up where it left off.
        data.emergencySnapshot = snapshot
        #expect(data.signIn(as: "uid-b", unfinished: snapshot.unfinished) == .hold)
        #expect(neverSyncedOld.signIn(as: "uid-b", unfinished: snapshot.unfinished) == .hold)
        #expect(data.signIn(as: "uid-a", unfinished: snapshot.unfinished) == .adopt)

        // The cancel waiting in the outbox still belongs to A.
        (snapshot, effects) = run(snapshot, .userIsOK(at: after(10)), .dispatchFailed(eventID: "e1", reason: "x", call: .cancel))
        #expect(snapshot.outbox.map(\.record.event.ownerUID) == ["uid-a"])
        #expect(data.signIn(as: "uid-b", unfinished: snapshot.unfinished) == .hold)

        // Once A's work is delivered, B replaces A's details instead of merging into them.
        (snapshot, _) = run(snapshot, .resolutionDelivered(eventID: "e1", call: .cancel), .dismiss)
        #expect(snapshot.unfinished.isEmpty)
        #expect(data.signIn(as: "uid-b", unfinished: []) == .replace)
        #expect(neverSyncedOld.signIn(as: "uid-b", unfinished: []) == .replace)
        #expect(AppSnapshot().signIn(as: "uid-b", unfinished: []) == .adopt)
    }

    @Test func anEmergencyFromAnOlderFileHasNoOwnerAndGoesOutAsTheAccountHoldingTheDetails() throws {
        let file = Data(#"{"id":"e1","kind":"fallDetected","triggeredAt":0}"#.utf8)
        let event = try JSONDecoder().decode(EmergencyEvent.self, from: file)
        #expect(event.ownerUID == nil)
        #expect(EmergencyAccount.sender(owner: event.ownerUID, holder: "uid-a") == "uid-a")
        #expect(EmergencyAccount.sender(owner: event.ownerUID, holder: nil) == nil)
    }
}

@Suite struct OutboxOperations {
    @Test func lateDuplicateCancelRefusalCannotRemoveReplacementResolve() {
        let event = EmergencyEvent(id: "e1", kind: .fallDetected, triggeredAt: t0, location: nil)
        let counting = EmergencySnapshot(current: .countdown(event, deadline: deadline, remote: .confirmed))
        // The cancel is sent, re-sent when the network returns, and the server has started alerting.
        var (snapshot, effects) = run(counting, .userIsOK(at: after(30)), .connectivityRestored(at: after(31)),
                                      .refused(eventID: "e1", alreadyAlerting, call: .cancel))
        #expect(snapshot.outbox.map(\.record.outcome) == [.markedSafe])
        #expect(effects.contains(.resolveRemote(eventID: "e1", .markedSafe)))

        // The second cancel's refusal, a late cancel failure and a late cancel acceptance answer a call the
        // entry no longer holds.
        (snapshot, effects) = run(snapshot, .refused(eventID: "e1", alreadyAlerting, call: .cancel),
                                  .dispatchFailed(eventID: "e1", reason: "timeout", call: .cancel),
                                  .resolutionDelivered(eventID: "e1", call: .cancel))
        #expect(snapshot.outbox == [PendingResolution(record: EmergencyRecord(event: event, outcome: .markedSafe,
                                                                               resolvedAt: after(30), attempts: []))])
        #expect(snapshot.current == .resolved(event, outcome: .markedSafe, at: after(30), remote: .pending))
        #expect(effects.isEmpty)

        // The all-clear itself fails and is still retried until it is delivered.
        (snapshot, effects) = run(snapshot, .dispatchFailed(eventID: "e1", reason: "offline", call: .resolve),
                                  .retryDue(eventID: "e1", at: after(40)))
        #expect(effects.contains(.retryDispatch(eventID: "e1", after: .seconds(2))))
        #expect(effects.contains(.resolveRemote(eventID: "e1", .markedSafe)))
        (snapshot, _) = run(snapshot, .resolutionDelivered(eventID: "e1", call: .resolve))
        #expect(snapshot.outbox.isEmpty)
        #expect(snapshot.current.resolutionDelivery == .delivered)
    }

    @Test func aLateArmRefusalNeverEndsAnOutstandingCancel() {
        let event = EmergencyEvent(id: "e1", kind: .fallDetected, triggeredAt: t0, location: nil)
        let counting = EmergencySnapshot(current: .countdown(event, deadline: deadline, remote: .pending))
        let rateLimited = Refusal(code: "rate-limited", message: "Too many.")
        let (snapshot, _) = run(counting, .userIsOK(at: after(5)), .refused(eventID: "e1", rateLimited, call: .arm),
                                .armFailed(eventID: "e1", reason: "late"))
        #expect(snapshot.outbox.map(\.record.outcome) == [.cancelled])
        #expect(snapshot.current.resolutionDelivery == .sending)
    }
}

@Suite struct ServerTruth {
    private let event = EmergencyEvent(id: "e1", kind: .fallDetected, triggeredAt: t0, location: nil)
    private let attempts = [ContactAttempt(contactID: "c1", status: .texted, updatedAt: after(70))]

    @Test func restoredPhoneAdoptsCancelAndResolveFromAnotherDevice() {
        // Restored alerting; the other device marked the person safe. The watch says resolved.
        let alerting = EmergencySnapshot(current: .alerting(event, attempts: attempts, since: deadline, remote: .confirmed))
        var (snapshot, effects) = run(EmergencySnapshot(), .restored(alerting, now: after(300)),
                                      .endedRemotely(eventID: "e1", .markedSafe, at: after(301)),
                                      .retryDue(eventID: "e1", at: after(310)), .connectivityRestored(at: after(311)))
        #expect(snapshot == EmergencySnapshot(current: .resolved(event, outcome: .markedSafe, at: after(301),
                                                                 remote: .confirmed)))
        #expect(snapshot.current.resolutionDelivery == .delivered)
        #expect(effects.contains(.archive(EmergencyRecord(event: event, outcome: .markedSafe, resolvedAt: after(301),
                                                          attempts: attempts))))
        #expect(effects.contains(.stopLocationTracking))
        #expect(!effects.contains(.resolveRemote(eventID: "e1", .markedSafe)))

        // Restored counting down; the other device said "I'm OK". The watch says cancelled.
        let counting = EmergencySnapshot(current: .countdown(event, deadline: deadline, remote: .confirmed))
        (snapshot, effects) = run(EmergencySnapshot(), .restored(counting, now: after(10)),
                                  .endedRemotely(eventID: "e1", .cancelled, at: after(11)), .deadlineReached(at: deadline))
        #expect(snapshot.current == .resolved(event, outcome: .cancelled, at: after(11), remote: .confirmed))
        #expect(!effects.contains(.cancelRemote(eventID: "e1")))

        // A repeat arm from a restored, failing alert is answered "resolved" or "cancelled": the emergency is
        // over, not armed, and nothing more is sent for it.
        let failing = EmergencySnapshot(current: .alerting(event, attempts: [], since: deadline,
                                                           remote: .failing(attempts: 2, reason: "offline")))
        for (status, outcome) in [("resolved", EmergencyOutcome.markedSafe), ("cancelled", .cancelled)] {
            let answer = Input.reply(EmergencyReply(id: "e1", status: status), to: .arm, eventID: "e1",
                                     armedFor: deadline, at: after(400))
            #expect(answer == .endedRemotely(eventID: "e1", outcome, at: after(400)))
            (snapshot, effects) = run(EmergencySnapshot(), .restored(failing, now: after(399)), answer,
                                      .retryDue(eventID: "e1", at: after(401)), .connectivityRestored(at: after(402)))
            #expect(snapshot.current == .resolved(event, outcome: outcome, at: after(400), remote: .confirmed), "\(status)")
            #expect(effects.filter { if case .arm = $0 { true } else { false } }.count == 1, "\(status)") // the restore's
            #expect(!effects.contains { if case .retryDispatch = $0 { true } else { false } }, "\(status)")
        }

        // The watch reads the server's terminal states as endings; failed stays attempts.
        let update = { (status: String) in
            EmergencyProgress.update(status: status, armedPhones: ["+1"], circle: [], attempts: [], failureReason: nil,
                                     at: t0)
        }
        #expect(update("cancelled") == .ended(.cancelled))
        #expect(update("resolved") == .ended(.markedSafe))
        guard case .attempts(let failed) = update("failed") else { Issue.record("failed is not attempts"); return }
        #expect(failed.map(\.status) == [.failed(reason: "Couldn't be reached.")])
        #expect(update("armed") == nil)
        #expect(EmergencyProgress.update(status: "cancelled", armedPhones: nil, circle: [], attempts: [], failureReason: nil,
                                         at: t0) == .ended(.cancelled))
        #expect(EmergencyProgress.update(status: "alerting", armedPhones: nil, circle: [], attempts: [], failureReason: nil,
                                         at: t0) == nil)
    }

    @Test func anOutboxEntryTakesTheServersOutcome() {
        // This phone's cancel is waiting; the other device marked the person safe after alerting began.
        let resolved = EmergencyState.resolved(event, outcome: .cancelled, at: after(30), remote: .failing(attempts: 1, reason: "x"))
        let outbox = [PendingResolution(record: EmergencyRecord(event: event, outcome: .cancelled, resolvedAt: after(30),
                                                                attempts: []), failures: 1)]
        let (snapshot, effects) = run(EmergencySnapshot(current: resolved, outbox: outbox),
                                      .endedRemotely(eventID: "e1", .markedSafe, at: after(90)),
                                      .retryDue(eventID: "e1", at: after(91)))
        #expect(snapshot == EmergencySnapshot(current: .resolved(event, outcome: .markedSafe, at: after(30), remote: .confirmed)))
        #expect(effects == [.archive(EmergencyRecord(event: event, outcome: .markedSafe, resolvedAt: after(30), attempts: []))])
        #expect(!sendsAnything(effects))
    }

    @Test func eachCallAcceptsOnlyTheStatesItCanReturn() {
        func answer(_ status: String, _ call: RemoteCall, id: String = "e1") -> Input {
            .reply(EmergencyReply(id: id, status: status), to: call, eventID: "E1", armedFor: deadline, at: t0)
        }
        #expect(answer("armed", .arm) == .armed(eventID: "E1", deadline: deadline))
        #expect(answer("alerting", .arm) == .armed(eventID: "E1", deadline: deadline))
        #expect(answer("alerting", .alertNow) == .armed(eventID: "E1"))
        #expect(answer("resolved", .alertNow) == .endedRemotely(eventID: "E1", .markedSafe, at: t0))
        #expect(answer("cancelled", .cancel) == .resolutionDelivered(eventID: "E1", call: .cancel))
        #expect(answer("resolved", .resolve) == .resolutionDelivered(eventID: "E1", call: .resolve))
        // What a call cannot answer is a failure to retry, never success.
        for (status, call) in [("alerting", RemoteCall.cancel), ("armed", .cancel), ("armed", .resolve),
                               ("cancelled", .resolve), ("armed", .alertNow), ("cancelled", .alertNow), ("?", .resolve)] {
            guard case .dispatchFailed(_, _, call) = answer(status, call) else {
                Issue.record("\(call) answered \(status) was not a failure")
                continue
            }
        }
        guard case .armFailed = answer("paused", .arm) else { Issue.record("arm answered paused"); return }
        guard case .armFailed = answer("armed", .arm, id: "e2") else { Issue.record("another emergency"); return }
    }
}

/// R1: the person's own "I'm OK" wins over an alert that has not started, whatever this phone's clock says.
@Suite struct OwnOKWins {
    private let event = EmergencyEvent(id: "e1", kind: .fallDetected, triggeredAt: t0, location: nil, ownerUID: "uid-a")

    @Test func aCancelTheServerAcceptedAfterThePhonesDeadlineSaysNobodyWasAlerted() {
        let confirmed = EmergencySnapshot(current: .countdown(event, deadline: deadline, remote: .confirmed))
        // The phone's clock passed the deadline; the server's task has not run, so it is still armed.
        var (snapshot, effects) = run(confirmed, .deadlineReached(at: after(61)), .markSafe(at: after(62)))
        #expect(effects.contains(.resolveRemote(eventID: "e1", .markedSafe)))
        let notAlerted = Refusal(code: Refusal.notAlerted, message: "Not alerted.")
        (snapshot, effects) = run(snapshot, .refused(eventID: "e1", notAlerted, call: .resolve))
        #expect(effects.contains(.cancelRemote(eventID: "e1")))
        let accepted = Input.reply(EmergencyReply(id: "e1", status: "cancelled"), to: .cancel, eventID: "e1",
                                   armedFor: nil, at: after(63))
        (snapshot, effects) = run(snapshot, accepted, .deadlineReached(at: after(64)), .retryDue(eventID: "e1", at: after(65)))
        #expect(snapshot == EmergencySnapshot(current: .resolved(event, outcome: .cancelled, at: after(62), remote: .confirmed)))
        #expect(snapshot.current.resolutionDelivery == .delivered)
        #expect(!sendsAnything(effects))
    }

    @Test func aCancelSentBeforeTheDeadlineAndAcceptedAfterItStillCancels() {
        let confirmed = EmergencySnapshot(current: .countdown(event, deadline: deadline, remote: .confirmed))
        let accepted = Input.reply(EmergencyReply(id: "e1", status: "cancelled"), to: .cancel, eventID: "e1",
                                   armedFor: nil, at: after(70))
        let (snapshot, effects) = run(confirmed, .userIsOK(at: after(59)), .deadlineReached(at: after(61)), accepted)
        #expect(snapshot == EmergencySnapshot(current: .resolved(event, outcome: .cancelled, at: after(59), remote: .confirmed)))
        #expect(effects.filter { if case .alertNowRemote = $0 { true } else if case .arm = $0 { true } else { false } }.isEmpty)
    }

    @Test func aWatchedCancelEndsAnAlertingScreenAsCancelled() {
        let alerting = EmergencySnapshot(current: .alerting(event, attempts: [], since: deadline, remote: .confirmed))
        let (snapshot, _) = run(alerting, .endedRemotely(eventID: "e1", .cancelled, at: after(62)))
        #expect(snapshot.current == .resolved(event, outcome: .cancelled, at: after(62), remote: .confirmed))
    }

    /// The deadline passed, then the resolve committed before any contact was claimed: the backend makes every
    /// attempt terminal (or writes none), and the resolved screen ends on "nobody to tell", not "being texted".
    @Test func aResolveBeforeAnyDispatchEndsOnNobodyToTell() {
        let phones = ["+14155550101", "+14155550102"]
        let none = AllClearProgress(armedPhones: phones, circle: [], attempts: [])
        #expect(none.hadNobodyToTell && !none.awaitsRecipients && none.receipts.isEmpty)
        let neverSent = ["sms", "call", "push"].flatMap { channel in
            phones.indices.map {
                RemoteAttempt(contactIndex: $0, channel: channel, purpose: "alert", status: "failed", updatedAt: after(62),
                              failureReason: "You marked yourself safe before this was sent.")
            }
        }
        let terminal = AllClearProgress(armedPhones: phones, circle: [], attempts: neverSent)
        #expect(terminal.hadNobodyToTell && !terminal.awaitsRecipients)
    }
}

/// sol 7: a callable's `failed` is the server saying it tried and got through to nobody.
@Suite struct ServerFailure {
    private let event = EmergencyEvent(id: "e1", kind: .fallDetected, triggeredAt: t0, location: nil, ownerUID: "uid-a")

    private func failed(_ call: RemoteCall, at: Date) -> Input {
        .reply(EmergencyReply(id: "e1", status: "failed"), to: call, eventID: "e1", armedFor: deadline, at: at)
    }

    @Test func aFailedArmReplyWithNoWatchUpdateShowsTheDirectFallback() {
        // A restored, failing alert repeats its arm; the server already gave up. No progress update follows.
        let failing = EmergencySnapshot(current: .alerting(event, attempts: [], since: deadline,
                                                           remote: .failing(attempts: 2, reason: "offline")))
        let (snapshot, effects) = run(failing, failed(.arm, at: after(400)), .retryDue(eventID: "e1", at: after(401)),
                                      .connectivityRestored(at: after(402)))
        #expect(snapshot.current.canFallBackToDirectCall)
        guard case .alerting(_, _, _, .refused(let refusal)) = snapshot.current else {
            Issue.record("not a final failure: \(snapshot.current)")
            return
        }
        #expect(refusal.code == Refusal.alertsFailed)
        #expect(!sendsAnything(effects))
        // An earlier arm's answer arriving after it cannot bring back "being alerted".
        let (late, _) = run(snapshot, .armed(eventID: "e1", deadline: deadline))
        #expect(late.current.canFallBackToDirectCall)
    }

    @Test func staleProgressAfterAFailedReplyKeepsTheFallback() {
        // The failed reply lands first; a progress update read from an older snapshot (someone still queued or
        // being called) arrives after it, then a late "armed" and another failure.
        let alerting = EmergencySnapshot(current: .alerting(event, attempts: [], since: deadline, remote: .pending))
        let stale = [ContactAttempt(contactID: "c1", status: .queued, updatedAt: after(10)),
                     ContactAttempt(contactID: "c2", status: .calling, updatedAt: after(10))]
        let (snapshot, effects) = run(alerting, failed(.alertNow, at: after(20)),
                                      .attemptsUpdated(eventID: "e1", stale, at: after(21)),
                                      .armed(eventID: "e1", deadline: deadline),
                                      .armFailed(eventID: "e1", reason: "offline"))
        #expect(snapshot.current.canFallBackToDirectCall, "the server's failure stands")
        guard case .alerting(_, let attempts, _, .refused(let refusal)) = snapshot.current else {
            Issue.record("the final failure was reset: \(snapshot.current)")
            return
        }
        #expect(refusal.code == Refusal.alertsFailed)
        #expect(attempts == stale, "the details still show")
        #expect(!sendsAnything(effects))
    }

    @Test func aFailedReplyDuringTheCountdownGoesStraightToTheFallback() {
        let counting = EmergencySnapshot(current: .countdown(event, deadline: deadline, remote: .failing(attempts: 1, reason: "x")))
        let (snapshot, effects) = run(counting, failed(.arm, at: after(30)), .deadlineReached(at: deadline))
        guard case .alerting(_, [], let since, .refused) = snapshot.current else {
            Issue.record("not alerting with the fallback: \(snapshot.current)")
            return
        }
        #expect(since == after(30))
        #expect(snapshot.current.canFallBackToDirectCall)
        #expect(effects.contains(.cancelNotifications))
        #expect(!sendsAnything(effects))
    }

    @Test func aFailedAlertNowReplyShowsTheDirectFallback() {
        let alerting = EmergencySnapshot(current: .alerting(event, attempts: [], since: after(20), remote: .pending))
        let (snapshot, effects) = run(alerting, failed(.alertNow, at: after(21)))
        #expect(snapshot.current.canFallBackToDirectCall)
        #expect(!sendsAnything(effects))
        // Later progress is still the server's word, and it says nobody was reached.
        let (later, _) = run(snapshot, .attemptsUpdated(eventID: "e1", [ContactAttempt(contactID: "c1",
            status: .failed(reason: "Couldn't be reached."), updatedAt: after(30))], at: after(30)))
        #expect(later.current.canFallBackToDirectCall)
    }

    @Test func anArmTheServerStillHoldsForALaterDeadlineIsNotAlerting() {
        // An arm sent for "now" while alerting, answered "armed" with the original, later deadline (the
        // phone's clock ran ahead of the server's): the server is still counting down, so it is retried.
        let answer = Input.reply(EmergencyReply(id: "e1", status: "armed", deadline: deadline.timeIntervalSince1970 * 1000),
                                 to: .arm, eventID: "e1", armedFor: after(20), at: after(21))
        guard case .armFailed = answer else { Issue.record("taken as armed: \(answer)"); return }
        let same = Input.reply(EmergencyReply(id: "e1", status: "armed", deadline: (deadline.timeIntervalSince1970 * 1000).rounded()),
                               to: .arm, eventID: "e1", armedFor: deadline, at: after(1))
        #expect(same == .armed(eventID: "e1", deadline: deadline))
    }
}
