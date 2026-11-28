import Foundation
import Testing
@testable import RescueMateCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private let machine = EmergencyMachine(countdown: 60)
private let here = Coordinate(latitude: 51.5, longitude: -0.12, accuracy: 8, timestamp: t0)
private let event = EmergencyEvent(id: "e1", kind: .manualSOS, triggeredAt: t0, location: here)
private let deadline = t0.addingTimeInterval(60)

private func after(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

/// Runs inputs from `state`, returning the final state and every effect except logs.
private func run(_ state: EmergencyState, _ inputs: EmergencyMachine.Input...) -> (EmergencyState, [EmergencyMachine.Effect]) {
    var state = state
    var effects: [EmergencyMachine.Effect] = []
    for input in inputs {
        let result = machine.reduce(state, input)
        state = result.state
        effects += result.effects.filter { if case .log = $0 { false } else { true } }
    }
    return (state, effects)
}

private func countdown(_ remote: RemoteStatus = .pending) -> EmergencyState {
    .countdown(event, deadline: deadline, remote: remote)
}

private func alerting(_ remote: RemoteStatus, since: Date = deadline, attempts: [ContactAttempt] = []) -> EmergencyState {
    .alerting(event, attempts: attempts, since: since, remote: remote)
}

private let trigger = EmergencyMachine.Input.trigger(.manualSOS, id: "e1", at: t0, location: here)

@Suite struct Trigger {
    @Test func startsCountdownAndArmsTheBackend() {
        let (state, effects) = run(.idle, trigger)
        #expect(state == countdown())
        #expect(effects == [.persist(countdown()), .arm(ArmRequest(event: event, deadline: deadline)),
                            .scheduleDeadlineNotification(at: deadline), .startLocationTracking])
    }

    @Test func countdownLengthComesFromTheMachine() {
        let short = EmergencyMachine(countdown: 30)
        let (state, _) = short.reduce(.idle, trigger)
        #expect(state == .countdown(event, deadline: after(30), remote: .pending))
    }

    @Test func secondTriggerIsIgnoredInEveryActiveState() {
        let second = EmergencyMachine.Input.trigger(.fallDetected, id: "e2", at: after(5), location: nil)
        for state in [countdown(), alerting(.confirmed)] {
            let result = machine.reduce(state, second)
            #expect(result.state == state)
            #expect(result.effects.allSatisfy { if case .log = $0 { true } else { false } })
            #expect(!result.effects.isEmpty, "a rejected trigger is logged")
        }
    }

    @Test func incomingAlertNeverStartsACountdown() {
        let (state, effects) = run(.idle, .trigger(.incoming, id: "x", at: t0, location: nil))
        #expect(state == .idle)
        #expect(effects.isEmpty)
    }

    @Test func aNewTriggerAfterAResolutionStartsAgain() {
        let resolved = EmergencyState.resolved(event, outcome: .cancelled, at: after(10), remote: .confirmed)
        let (state, _) = run(resolved, .trigger(.fallDetected, id: "e2", at: after(100), location: nil))
        #expect(state.event?.id == "e2")
    }
}

@Suite struct Countdown {
    @Test func armedConfirmsTheRemote() {
        #expect(run(countdown(), .armed(eventID: "e1")).0 == countdown(.confirmed))
    }

    @Test func imOKBeforeTheDeadlineCancels() {
        let (state, effects) = run(countdown(.confirmed), .userIsOK(at: after(59)))
        #expect(state == .resolved(event, outcome: .cancelled, at: after(59), remote: .pending))
        #expect(effects == [
            .persist(state), .cancelRemote(eventID: "e1"), .cancelNotifications, .stopLocationTracking,
            .archive(EmergencyRecord(event: event, outcome: .cancelled, resolvedAt: after(59), attempts: [])),
        ])
    }

    @Test func alertNowSkipsTheRestOfTheCountdown() {
        let (state, effects) = run(countdown(.confirmed), .alertNow(at: after(20)))
        #expect(state == alerting(.pending, since: after(20)))
        #expect(effects == [.persist(state), .cancelNotifications, .alertNowRemote(eventID: "e1")])
    }

    @Test func alertNowWhileUnarmedArmsWithTheNewDeadline() {
        let (state, effects) = run(countdown(.pending), .alertNow(at: after(20)))
        #expect(state == alerting(.pending, since: after(20)))
        #expect(effects.contains(.arm(ArmRequest(event: event, deadline: after(20)))))
    }

    @Test func deadlineWithArmedBackendNeedsNoCall() {
        let (state, effects) = run(countdown(.confirmed), .deadlineReached(at: deadline))
        #expect(state == alerting(.confirmed))
        #expect(!state.canFallBackToDirectCall)
        #expect(effects == [.persist(state), .cancelNotifications])
    }

    @Test func anEarlyTimerDoesNothing() {
        let (state, effects) = run(countdown(), .deadlineReached(at: after(59.9)))
        #expect(state == countdown())
        #expect(effects.isEmpty)
    }

    @Test func backendAlertingFirstMovesToAlerting() {
        let attempts = [ContactAttempt(contactID: "c1", status: .calling, updatedAt: after(59))]
        let (state, _) = run(countdown(.confirmed), .attemptsUpdated(eventID: "e1", attempts, at: after(59)))
        #expect(state == alerting(.confirmed, since: after(59), attempts: attempts))
    }
}

@Suite struct CancelRacingTheDeadline {
    @Test func imOKAtTheDeadlineMarksSafeAndTellsTheCircle() {
        let (state, effects) = run(countdown(.confirmed), .userIsOK(at: deadline))
        #expect(state == .resolved(event, outcome: .markedSafe, at: deadline, remote: .pending))
        #expect(effects.contains(.resolveRemote(eventID: "e1", .markedSafe)))
        #expect(!effects.contains(.cancelRemote(eventID: "e1")))
    }

    @Test func deadlineFirstThenImOKGivesTheSameOutcome() {
        let (state, effects) = run(countdown(.confirmed), .deadlineReached(at: deadline), .userIsOK(at: after(60.2)))
        #expect(state == .resolved(event, outcome: .markedSafe, at: after(60.2), remote: .pending))
        #expect(effects.contains(.resolveRemote(eventID: "e1", .markedSafe)))
    }

    @Test func imOKFirstThenTheDeadlineIsIgnored() {
        let (state, _) = run(countdown(.confirmed), .userIsOK(at: after(59.9)), .deadlineReached(at: deadline))
        #expect(state == .resolved(event, outcome: .cancelled, at: after(59.9), remote: .pending))
    }
}

@Suite struct ArmFailure {
    @Test func failureRetriesWithBackoffAndStaysInCountdown() {
        let (state, effects) = run(countdown(), .armFailed(eventID: "e1", reason: "offline"))
        #expect(state == countdown(.failing(attempts: 1, reason: "offline")))
        #expect(effects.contains(.retryDispatch(eventID: "e1", after: .seconds(2))))
    }

    @Test func retryDueResendsArm() {
        let (_, effects) = run(countdown(.failing(attempts: 1, reason: "offline")), .retryDue(eventID: "e1"))
        #expect(effects == [.arm(ArmRequest(event: event, deadline: deadline))])
    }

    @Test func backoffGrowsAndCaps() {
        #expect((1...7).map(EmergencyMachine.retryDelay(afterFailures:)) ==
                [.seconds(2), .seconds(4), .seconds(8), .seconds(16), .seconds(30), .seconds(30), .seconds(30)])
        let (state, effects) = run(countdown(.failing(attempts: 4, reason: "a")), .armFailed(eventID: "e1", reason: "b"))
        #expect(state == countdown(.failing(attempts: 5, reason: "b")))
        #expect(effects.contains(.retryDispatch(eventID: "e1", after: .seconds(30))))
    }

    @Test func recoveryBeforeTheDeadline() {
        let (state, _) = run(countdown(), .armFailed(eventID: "e1", reason: "offline"), .retryDue(eventID: "e1"),
                             .armed(eventID: "e1"), .deadlineReached(at: deadline))
        #expect(state == alerting(.confirmed))
        #expect(!state.canFallBackToDirectCall)
    }

    @Test func stillOfflineAtTheDeadlineOffersTheDirectCallAndKeepsTrying() {
        let failing = RemoteStatus.failing(attempts: 3, reason: "offline")
        let (state, effects) = run(countdown(failing), .deadlineReached(at: deadline))
        #expect(state == alerting(failing))
        #expect(state.canFallBackToDirectCall)
        #expect(effects.contains(.arm(ArmRequest(event: event, deadline: deadline))))

        let (later, retry) = run(state, .armFailed(eventID: "e1", reason: "offline"), .retryDue(eventID: "e1"))
        #expect(later == alerting(.failing(attempts: 4, reason: "offline")))
        #expect(retry.contains(.retryDispatch(eventID: "e1", after: .seconds(16))))
        #expect(retry.last == .arm(ArmRequest(event: event, deadline: deadline)))

        let (recovered, _) = run(later, .armed(eventID: "e1"))
        #expect(!recovered.canFallBackToDirectCall)
    }

    @Test func alertNowFailureIsRetriedAsArmWithTheEarlierDeadline() {
        let (state, effects) = run(countdown(.confirmed), .alertNow(at: after(10)),
                                   .dispatchFailed(eventID: "e1", reason: "timeout"), .retryDue(eventID: "e1"))
        #expect(state == alerting(.failing(attempts: 1, reason: "timeout"), since: after(10)))
        #expect(effects.last == .arm(ArmRequest(event: event, deadline: after(10))))
    }

    @Test func retryDueWithoutAFailureDoesNothing() {
        #expect(run(countdown(.confirmed), .retryDue(eventID: "e1")).1.isEmpty)
    }

    @Test func answersAboutAnotherEventAreIgnored() {
        for input: EmergencyMachine.Input in [.armed(eventID: "old"), .armFailed(eventID: "old", reason: "x"),
                                              .retryDue(eventID: "old"), .attemptsUpdated(eventID: "old", [], at: t0)] {
            #expect(run(countdown(), input) == (countdown(), []))
        }
    }
}

@Suite struct Alerting {
    @Test func attemptsUpdateAndConfirm() {
        let attempts = [ContactAttempt(contactID: "c1", status: .reached, updatedAt: after(70)),
                        ContactAttempt(contactID: "c2", status: .failed(reason: "No answer"), updatedAt: after(70))]
        let (state, _) = run(alerting(.failing(attempts: 1, reason: "x")),
                             .attemptsUpdated(eventID: "e1", attempts, at: after(70)))
        #expect(state == alerting(.confirmed, attempts: attempts))
    }

    @Test func markSafeTellsTheCircleAndArchivesTheAttempts() {
        let attempts = [ContactAttempt(contactID: "c1", status: .reached, updatedAt: after(70))]
        let (state, effects) = run(alerting(.confirmed, attempts: attempts), .markSafe(at: after(90)))
        #expect(state == .resolved(event, outcome: .markedSafe, at: after(90), remote: .pending))
        #expect(effects == [
            .persist(state), .resolveRemote(eventID: "e1", .markedSafe), .cancelNotifications, .stopLocationTracking,
            .archive(EmergencyRecord(event: event, outcome: .markedSafe, resolvedAt: after(90), attempts: attempts)),
        ])
    }

    @Test func alertNowAndDeadlineDoNothingOnceAlerting() {
        #expect(run(alerting(.confirmed), .alertNow(at: after(70)), .deadlineReached(at: after(80))).1.isEmpty)
    }
}

@Suite struct Resolved {
    private let resolved = EmergencyState.resolved(event, outcome: .cancelled, at: after(10), remote: .pending)

    @Test func deliveryConfirms() {
        #expect(run(resolved, .resolutionDelivered(eventID: "e1")).0 ==
                .resolved(event, outcome: .cancelled, at: after(10), remote: .confirmed))
    }

    @Test func aFailedCancelIsRetriedUntilDelivered() {
        let (state, effects) = run(resolved, .dispatchFailed(eventID: "e1", reason: "offline"), .retryDue(eventID: "e1"),
                                   .resolutionDelivered(eventID: "e1"))
        #expect(state == .resolved(event, outcome: .cancelled, at: after(10), remote: .confirmed))
        #expect(effects.contains(.retryDispatch(eventID: "e1", after: .seconds(2))))
        #expect(effects.contains(.cancelRemote(eventID: "e1")))
    }

    @Test func dismissReturnsToIdle() {
        let confirmed = EmergencyState.resolved(event, outcome: .markedSafe, at: after(90), remote: .confirmed)
        #expect(run(confirmed, .dismiss) == (.idle, [.persist(.idle)]))
    }

    @Test func dismissBeforeDeliverySendsOnceMore() {
        let (state, effects) = run(.resolved(event, outcome: .markedSafe, at: after(90), remote: .failing(attempts: 2, reason: "x")),
                                   .dismiss)
        #expect(state == .idle)
        #expect(effects == [.persist(.idle), .resolveRemote(eventID: "e1", .markedSafe)])
    }

    @Test func cancellingIsOnlyPossibleInTheCountdown() {
        #expect(run(.idle, .userIsOK(at: t0), .alertNow(at: t0), .markSafe(at: t0), .dismiss) == (.idle, []))
    }
}

@Suite struct Restore {
    @Test func beforeTheDeadlineResumesTheCountdown() {
        let (state, effects) = run(.idle, .restored(countdown(.confirmed), now: after(30)))
        #expect(state == countdown(.confirmed))
        #expect(effects == [.persist(state), .scheduleDeadlineNotification(at: deadline), .startLocationTracking])
    }

    @Test func beforeTheDeadlineUnarmedArmsAgain() {
        let (_, effects) = run(.idle, .restored(countdown(.failing(attempts: 2, reason: "x")), now: after(30)))
        #expect(effects.first(where: { if case .arm = $0 { true } else { false } }) ==
                .arm(ArmRequest(event: event, deadline: deadline)))
    }

    @Test func afterTheDeadlineGoesStraightToAlerting() {
        let (state, effects) = run(.idle, .restored(countdown(.confirmed), now: after(600)))
        #expect(state == alerting(.confirmed))
        #expect(effects == [.persist(state), .cancelNotifications, .startLocationTracking])
    }

    @Test func afterTheDeadlineUnarmedArmsForNowAndOffersTheDirectCall() {
        let (state, effects) = run(.idle, .restored(countdown(.pending), now: after(600)))
        #expect(state.canFallBackToDirectCall)
        #expect(effects.contains(.arm(ArmRequest(event: event, deadline: deadline))))
    }

    @Test func alertingResumesTrackingAndRetries() {
        let (state, effects) = run(.idle, .restored(alerting(.failing(attempts: 1, reason: "x")), now: after(600)))
        #expect(state == alerting(.failing(attempts: 1, reason: "x")))
        #expect(effects.contains(.startLocationTracking))
        #expect(effects.contains(.arm(ArmRequest(event: event, deadline: deadline))))
    }

    @Test func aDeliveredResolutionIsNotShownAgain() {
        let resolved = EmergencyState.resolved(event, outcome: .cancelled, at: after(10), remote: .confirmed)
        #expect(run(.idle, .restored(resolved, now: after(600))) == (.idle, []))
    }

    @Test func anUndeliveredResolutionIsSentAgain() {
        let resolved = EmergencyState.resolved(event, outcome: .cancelled, at: after(10), remote: .pending)
        let (state, effects) = run(.idle, .restored(resolved, now: after(600)))
        #expect(state == resolved)
        #expect(effects == [.persist(resolved), .cancelRemote(eventID: "e1")])
    }

    @Test func restoreIsOnlyAcceptedFromIdle() {
        #expect(run(countdown(), .restored(alerting(.confirmed), now: after(600))) == (countdown(), []))
    }

    @Test func snapshotSurvivesJSON() throws {
        for state in [EmergencyState.idle, countdown(.failing(attempts: 2, reason: "offline")),
                      alerting(.confirmed, attempts: [ContactAttempt(contactID: "c", status: .failed(reason: "busy"), updatedAt: after(61.25))]),
                      .resolved(event, outcome: .markedSafe, at: after(99.5), remote: .pending)] {
            let data = try JSONEncoder().encode(state)
            #expect(try JSONDecoder().decode(EmergencyState.self, from: data) == state)
        }
    }
}
