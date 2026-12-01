import Foundation
import Testing
@testable import RescueMateCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private let machine = EmergencyMachine(countdown: 60)
private let here = Coordinate(latitude: 51.5, longitude: -0.12, accuracy: 8, timestamp: t0)
private let event = EmergencyEvent(id: "e1", kind: .fallDetected, triggeredAt: t0, location: here)
private let deadline = t0.addingTimeInterval(60)

private typealias Effect = EmergencyMachine.Effect
private typealias Input = EmergencyMachine.Input

private func after(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

/// Runs inputs from `state` and `outbox`, returning the final snapshot and every effect except logs.
private func run(_ state: EmergencyState, outbox: [PendingResolution] = [], _ inputs: Input...)
    -> (EmergencySnapshot, [Effect]) {
    var snapshot = EmergencySnapshot(current: state, outbox: outbox)
    var effects: [Effect] = []
    for input in inputs {
        let result = machine.reduce(snapshot, input)
        snapshot = result.snapshot
        effects += result.effects.filter { if case .log = $0 { false } else { true } }
    }
    return (snapshot, effects)
}

private func countdown(_ remote: RemoteStatus = .pending) -> EmergencyState {
    .countdown(event, deadline: deadline, remote: remote)
}

private func alerting(_ remote: RemoteStatus, since: Date = deadline, attempts: [ContactAttempt] = []) -> EmergencyState {
    .alerting(event, attempts: attempts, since: since, remote: remote)
}

private func record(_ outcome: EmergencyOutcome, at: Date, attempts: [ContactAttempt] = []) -> EmergencyRecord {
    EmergencyRecord(event: event, outcome: outcome, resolvedAt: at, attempts: attempts)
}

private func pending(_ outcome: EmergencyOutcome, at: Date, failures: Int = 0) -> PendingResolution {
    PendingResolution(record: record(outcome, at: at), failures: failures)
}

private func snapshot(_ state: EmergencyState, _ outbox: [PendingResolution] = []) -> EmergencySnapshot {
    EmergencySnapshot(current: state, outbox: outbox)
}

private let alreadyAlerting = Refusal(code: Refusal.alreadyAlerting, message: "Your circle is already being alerted.")
private let permanentRefusals = ["rate-limited", "too-old", "invalid", "not-found", "already-ended", "not-alerted"]
    .map { Refusal(code: $0, message: "Refused: \($0).") }

private let trigger = Input.trigger(.fallDetected, id: "e1", at: t0, location: here, hasCircle: true)

@Suite struct Trigger {
    @Test func startsCountdownAndArmsTheBackend() {
        let (result, effects) = run(.idle, trigger)
        #expect(result == snapshot(countdown()))
        #expect(effects == [.persist(result), .arm(ArmRequest(event: event, deadline: deadline)),
                            .scheduleDeadlineNotification(at: deadline), .startLocationTracking])
    }

    @Test func countdownLengthComesFromTheMachine() {
        let short = EmergencyMachine(countdown: 30)
        let result = short.reduce(EmergencySnapshot(), trigger)
        #expect(result.snapshot.current == .countdown(event, deadline: after(30), remote: .pending))
    }

    @Test func automaticTriggersUseTheSetting() {
        for kind in [TriggerKind.fallDetected, .abnormalHeartRate] {
            let input = Input.trigger(kind, id: "e1", at: t0, location: nil, hasCircle: true)
            let result = EmergencyMachine(countdown: 90).reduce(EmergencySnapshot(), input)
            guard case .countdown(_, let deadline, _) = result.snapshot.current else { Issue.record(); return }
            #expect(deadline == after(90))
        }
    }

    @Test func aHeldSOSCountsDownTenSecondsWhateverTheSetting() {
        let sos = Input.trigger(.manualSOS, id: "e1", at: t0, location: nil, hasCircle: true)
        let (next, effects) = EmergencyMachine(countdown: 90).reduce(EmergencySnapshot(), sos)
        let event = EmergencyEvent(id: "e1", kind: .manualSOS, triggeredAt: t0, location: nil)
        #expect(next.current == .countdown(event, deadline: after(10), remote: .pending))
        #expect(effects.contains(.arm(ArmRequest(event: event, deadline: after(10)))))
        #expect(effects.contains(.scheduleDeadlineNotification(at: after(10))))
    }

    @Test func aRestoredSOSKeepsItsStoredDeadline() {
        let event = EmergencyEvent(id: "e1", kind: .manualSOS, triggeredAt: t0, location: nil)
        let saved = EmergencySnapshot(current: .countdown(event, deadline: after(10), remote: .confirmed))
        let (next, effects) = EmergencyMachine(countdown: 90).reduce(EmergencySnapshot(), .restored(saved, now: after(4)))
        guard case .countdown(_, let deadline, _) = next.current else { Issue.record(); return }
        #expect(deadline == after(10))
        #expect(effects.contains(.scheduleDeadlineNotification(at: after(10))))
    }

    @Test func secondTriggerIsIgnoredInEveryActiveState() {
        let second = Input.trigger(.fallDetected, id: "e2", at: after(5), location: nil, hasCircle: true)
        for state in [countdown(), alerting(.confirmed)] {
            let result = machine.reduce(snapshot(state), second)
            #expect(result.snapshot.current == state)
            #expect(result.effects.allSatisfy { if case .log = $0 { true } else { false } })
            #expect(!result.effects.isEmpty, "a rejected trigger is logged")
        }
    }

    @Test func incomingAlertNeverStartsACountdown() {
        #expect(run(.idle, .trigger(.incoming, id: "x", at: t0, location: nil, hasCircle: true)) == (snapshot(.idle), []))
    }

    @Test func aNewTriggerAfterAResolutionStartsAgain() {
        let resolved = EmergencyState.resolved(event, outcome: .cancelled, at: after(10), remote: .confirmed)
        let (result, _) = run(resolved, .trigger(.fallDetected, id: "e2", at: after(100), location: nil, hasCircle: true))
        #expect(result.current.event?.id == "e2")
    }
}

@Suite struct Countdown {
    @Test func armedConfirmsTheRemote() {
        #expect(run(countdown(), .armed(eventID: "e1")).0.current == countdown(.confirmed))
    }

    @Test func imOKBeforeTheDeadlineCancelsAndQueuesTheCancel() {
        let (result, effects) = run(countdown(.confirmed), .userIsOK(at: after(59)))
        #expect(result == snapshot(.resolved(event, outcome: .cancelled, at: after(59), remote: .pending),
                                   [pending(.cancelled, at: after(59))]))
        #expect(effects == [.persist(result), .cancelRemote(eventID: "e1"), .cancelNotifications, .stopLocationTracking,
                            .archive(record(.cancelled, at: after(59)))])
    }

    @Test func alertNowSkipsTheRestOfTheCountdown() {
        let (result, effects) = run(countdown(.confirmed), .alertNow(at: after(20)))
        #expect(result.current == alerting(.pending, since: after(20)))
        #expect(effects == [.persist(result), .cancelNotifications, .alertNowRemote(eventID: "e1")])
    }

    @Test func alertNowWhileUnarmedArmsWithTheNewDeadline() {
        let (result, effects) = run(countdown(.pending), .alertNow(at: after(20)))
        #expect(result.current == alerting(.pending, since: after(20)))
        #expect(effects.contains(.arm(ArmRequest(event: event, deadline: after(20)))))
    }

    @Test func deadlineWithArmedBackendNeedsNoCall() {
        let (result, effects) = run(countdown(.confirmed), .deadlineReached(at: deadline))
        #expect(result.current == alerting(.confirmed))
        #expect(!result.current.canFallBackToDirectCall)
        #expect(effects == [.persist(result), .cancelNotifications])
    }

    @Test func anEarlyTimerDoesNothing() {
        #expect(run(countdown(), .deadlineReached(at: after(59.9))) == (snapshot(countdown()), []))
    }

    @Test func backendAlertingFirstMovesToAlerting() {
        let attempts = [ContactAttempt(contactID: "c1", status: .calling, updatedAt: after(59))]
        let (result, _) = run(countdown(.confirmed), .attemptsUpdated(eventID: "e1", attempts, at: after(59)))
        #expect(result.current == alerting(.confirmed, since: after(59), attempts: attempts))
    }
}

@Suite struct CancelRacingTheDeadline {
    @Test func imOKAtTheDeadlineMarksSafeAndTellsTheCircle() {
        let (result, effects) = run(countdown(.confirmed), .userIsOK(at: deadline))
        #expect(result.current == .resolved(event, outcome: .markedSafe, at: deadline, remote: .pending))
        #expect(effects.contains(.resolveRemote(eventID: "e1", .markedSafe)))
        #expect(!effects.contains(.cancelRemote(eventID: "e1")))
    }

    @Test func deadlineFirstThenImOKGivesTheSameOutcome() {
        let (result, effects) = run(countdown(.confirmed), .deadlineReached(at: deadline), .userIsOK(at: after(60.2)))
        #expect(result.current == .resolved(event, outcome: .markedSafe, at: after(60.2), remote: .pending))
        #expect(effects.contains(.resolveRemote(eventID: "e1", .markedSafe)))
    }

    @Test func imOKFirstThenTheDeadlineIsIgnored() {
        let (result, _) = run(countdown(.confirmed), .userIsOK(at: after(59.9)), .deadlineReached(at: deadline))
        #expect(result.current == .resolved(event, outcome: .cancelled, at: after(59.9), remote: .pending))
    }

    // The notification's "I'm OK": it may cancel a running countdown and nothing else.
    @Test func theNotificationActionCancelsARunningCountdown() {
        let (result, effects) = run(countdown(.confirmed), .cancelCountdown(eventID: "e1", at: after(30)))
        #expect(result.current == .resolved(event, outcome: .cancelled, at: after(30), remote: .pending))
        #expect(effects.contains(.cancelRemote(eventID: "e1")))
    }

    @Test func theNotificationActionNeverMarksAnAlertingPersonSafe() {
        // Tapped at 59.9 s, but alerting began before the machine handled it.
        let alerting = run(countdown(.confirmed), .deadlineReached(at: deadline))
        let (result, effects) = run(countdown(.confirmed), .deadlineReached(at: deadline),
                                    .cancelCountdown(eventID: "e1", at: after(59.9)))
        #expect(result == alerting.0)
        #expect(!effects.contains(.resolveRemote(eventID: "e1", .markedSafe)))
        #expect(!effects.contains(.cancelRemote(eventID: "e1")))
    }

    @Test func theNotificationActionIsIgnoredAtTheDeadlineAndForAnotherEvent() {
        #expect(run(countdown(.confirmed), .cancelCountdown(eventID: "e1", at: deadline)).0.current == countdown(.confirmed))
        #expect(run(countdown(.confirmed), .cancelCountdown(eventID: "other", at: after(5))).0.current == countdown(.confirmed))
    }
}

/// Finding 1: the cancel reaches the backend after it has started alerting.
@Suite struct CancelRejected {
    private func expectAllClear(_ inputs: Input..., at resolvedAt: Date) {
        var snapshot = EmergencySnapshot(current: countdown(.confirmed))
        var effects: [Effect] = []
        for input in [.userIsOK(at: resolvedAt)] + inputs + [.refused(eventID: "e1", alreadyAlerting, call: .cancel)] {
            let result = machine.reduce(snapshot, input)
            snapshot = result.snapshot
            effects = result.effects
        }
        #expect(snapshot.current == .resolved(event, outcome: .markedSafe, at: resolvedAt, remote: .pending))
        #expect(snapshot.outbox == [pending(.markedSafe, at: resolvedAt)])
        #expect(effects.contains(.resolveRemote(eventID: "e1", .markedSafe)), "the all-clear goes out")
        #expect(effects.contains(.archive(record(.markedSafe, at: resolvedAt))), "history is corrected")
    }

    @Test func rejectedBeforeTheLocalDeadline() {
        expectAllClear(at: after(30))
    }

    @Test func rejectedAfterTheLocalDeadline() {
        // The rejection arrives a minute later, after failures and a retry.
        expectAllClear(.dispatchFailed(eventID: "e1", reason: "timeout", call: .cancel), .retryDue(eventID: "e1", at: after(90)),
                       at: after(55))
    }

    @Test func rejectedAfterTheScreenWasDismissed() {
        let (result, effects) = run(countdown(.confirmed), .userIsOK(at: after(30)), .dismiss,
                                    .refused(eventID: "e1", alreadyAlerting, call: .cancel))
        #expect(result == snapshot(.idle, [pending(.markedSafe, at: after(30))]))
        #expect(effects.suffix(2) == [.resolveRemote(eventID: "e1", .markedSafe), .archive(record(.markedSafe, at: after(30)))])
    }

    @Test func anAllClearRefusedAsAlreadyAlertingIsNotRewrittenAndLeavesTheOutbox() {
        let outbox = [pending(.markedSafe, at: after(90))]
        let (result, effects) = run(.idle, outbox: outbox, .refused(eventID: "e1", alreadyAlerting, call: .resolve))
        #expect(result == snapshot(.idle))
        #expect(!effects.contains { if case .archive = $0 { true } else { false } })
    }

    @Test func anAllClearRefusedAsNotAlertedBecomesACancel() {
        // The local deadline passed but the backend is still counting down: it would alert, so stop it.
        let notAlerted = Refusal(code: Refusal.notAlerted, message: "Contacts have not been alerted.")
        let (result, effects) = run(alerting(.confirmed), .markSafe(at: after(61)), .refused(eventID: "e1", notAlerted, call: .resolve))
        #expect(result == snapshot(.resolved(event, outcome: .cancelled, at: after(61), remote: .pending),
                                   [pending(.cancelled, at: after(61))]))
        #expect(effects.suffix(2) == [.cancelRemote(eventID: "e1"), .archive(record(.cancelled, at: after(61)))])

        let (delivered, _) = run(result.current, outbox: result.outbox, .resolutionDelivered(eventID: "e1", call: .cancel))
        #expect(delivered.current.resolutionDelivery == .delivered)
    }
}

/// Finding 2: undelivered resolutions are durable.
@Suite struct Outbox {
    private let resolved = EmergencyState.resolved(event, outcome: .cancelled, at: after(10), remote: .pending)
    private let cancel = [pending(.cancelled, at: after(10))]

    @Test func deliveryClearsTheEntryAndConfirmsTheScreen() {
        #expect(run(resolved, outbox: cancel, .resolutionDelivered(eventID: "e1", call: .cancel)).0 ==
                snapshot(.resolved(event, outcome: .cancelled, at: after(10), remote: .confirmed)))
    }

    @Test func aFailedCancelIsRetriedUntilDelivered() {
        let (result, effects) = run(resolved, outbox: cancel, .dispatchFailed(eventID: "e1", reason: "offline", call: .cancel),
                                    .retryDue(eventID: "e1", at: after(12)), .resolutionDelivered(eventID: "e1", call: .cancel))
        #expect(result == snapshot(.resolved(event, outcome: .cancelled, at: after(10), remote: .confirmed)))
        #expect(effects.contains(.retryDispatch(eventID: "e1", after: .seconds(2))))
        #expect(effects.contains(.cancelRemote(eventID: "e1")))
    }

    @Test func survivesDismiss() {
        let (result, effects) = run(resolved, outbox: cancel, .dismiss, .dispatchFailed(eventID: "e1", reason: "offline", call: .cancel),
                                    .retryDue(eventID: "e1", at: after(20)))
        #expect(result == snapshot(.idle, [pending(.cancelled, at: after(10), failures: 1)]))
        #expect(effects.last == .cancelRemote(eventID: "e1"))
    }

    @Test func survivesANewEmergency() {
        let second = EmergencyEvent(id: "e2", kind: .fallDetected, triggeredAt: after(30), location: nil)
        let (result, effects) = run(resolved, outbox: cancel,
                                    .trigger(.fallDetected, id: "e2", at: after(30), location: nil, hasCircle: true),
                                    .retryDue(eventID: "e1", at: after(31)), .resolutionDelivered(eventID: "e1", call: .cancel))
        #expect(result == snapshot(.countdown(second, deadline: after(90), remote: .pending)))
        #expect(effects.contains(.cancelRemote(eventID: "e1")))
    }

    @Test func survivesARestoreAndIsSentAtLaunch() {
        let saved = snapshot(.resolved(event, outcome: .markedSafe, at: after(90), remote: .failing(attempts: 3, reason: "x")),
                             [pending(.markedSafe, at: after(90), failures: 3)])
        let (result, effects) = run(.idle, .restored(saved, now: after(3600)))
        #expect(result == snapshot(.idle, saved.outbox), "the screen is not shown again; the entry stays")
        #expect(effects == [.persist(result), .resolveRemote(eventID: "e1", .markedSafe)])
    }

    @Test func isResentWhenTheNetworkReturns() {
        let outbox = [pending(.cancelled, at: after(10), failures: 4), pending(.markedSafe, at: after(20))]
        let (_, effects) = run(countdown(.failing(attempts: 2, reason: "offline")), outbox: outbox,
                               .connectivityRestored(at: after(40)))
        #expect(effects == [.cancelRemote(eventID: "e1"), .resolveRemote(eventID: "e1", .markedSafe),
                            .arm(ArmRequest(event: event, deadline: deadline))])
    }

    @Test func expiresAfterTwentyFourHours() {
        let day = PendingResolution.lifetime
        let (kept, keptEffects) = run(.idle, outbox: cancel, .retryDue(eventID: "e1", at: after(10 + day - 1)))
        #expect(kept.outbox == cancel)
        #expect(keptEffects == [.cancelRemote(eventID: "e1")])

        let (dropped, droppedEffects) = run(.idle, outbox: cancel, .retryDue(eventID: "e1", at: after(10 + day)))
        #expect(dropped.outbox.isEmpty)
        #expect(droppedEffects == [.persist(dropped)])

        let (restored, restoreEffects) = run(.idle, .restored(snapshot(.idle, cancel), now: after(10 + day)))
        #expect(restored.outbox.isEmpty)
        #expect(restoreEffects.isEmpty)
    }

    @Test func aResolutionReplacesAnEntryForTheSameEvent() {
        let (result, _) = run(alerting(.confirmed), outbox: cancel, .markSafe(at: after(90)))
        #expect(result.outbox == [pending(.markedSafe, at: after(90))])
    }
}

/// Finding 5: permanent refusals are never retried.
@Suite struct Refusals {
    @Test func aRefusedArmInTheCountdownStopsRetryingAndOffersTheDirectCallAtTheDeadline() {
        for refusal in permanentRefusals {
            let (refused, effects) = run(countdown(.failing(attempts: 2, reason: "offline")),
                                         .refused(eventID: "e1", refusal, call: .arm), .retryDue(eventID: "e1", at: after(10)),
                                         .connectivityRestored(at: after(11)), .armFailed(eventID: "e1", reason: "late"),
                                         .deadlineReached(at: deadline))
            #expect(refused.current == alerting(.refused(refusal)), "\(refusal.code)")
            #expect(refused.current.canFallBackToDirectCall)
            #expect(!refused.current.hasNobodyToAlert)
            #expect(!effects.contains { if case .arm = $0 { true } else if case .retryDispatch = $0 { true } else { false } })
        }
    }

    @Test func aRefusedAlertNowInAlertingStopsRetrying() {
        for refusal in permanentRefusals {
            let (result, effects) = run(countdown(.confirmed), .alertNow(at: after(10)), .refused(eventID: "e1", refusal, call: .alertNow),
                                        .dispatchFailed(eventID: "e1", reason: "late", call: .alertNow),
                                        .retryDue(eventID: "e1", at: after(20)), .connectivityRestored(at: after(21)))
            #expect(result.current == alerting(.refused(refusal), since: after(10)), "\(refusal.code)")
            #expect(result.current.canFallBackToDirectCall)
            #expect(!effects.contains { if case .arm = $0 { true } else if case .retryDispatch = $0 { true } else { false } })
        }
    }

    @Test func aRefusedAllClearLeavesTheOutboxAndSaysRefusedNotDelivered() {
        for refusal in permanentRefusals.filter({ $0.code != Refusal.notAlerted }) + [alreadyAlerting] {
            let resolved = EmergencyState.resolved(event, outcome: .markedSafe, at: after(90), remote: .failing(attempts: 1, reason: "x"))
            let (result, effects) = run(resolved, outbox: [pending(.markedSafe, at: after(90), failures: 1)],
                                        .refused(eventID: "e1", refusal, call: .resolve), .retryDue(eventID: "e1", at: after(95)))
            #expect(result == snapshot(.resolved(event, outcome: .markedSafe, at: after(90), remote: .refused(refusal))),
                    "\(refusal.code)")
            #expect(result.current.resolutionDelivery == .refused(refusal))
            #expect(effects == [.persist(result)])
        }
    }

    @Test func aRefusedCancelLeavesTheOutboxAndKeepsItsReason() {
        for refusal in permanentRefusals {
            let resolved = EmergencyState.resolved(event, outcome: .cancelled, at: after(10), remote: .pending)
            let (shown, _) = run(resolved, outbox: [pending(.cancelled, at: after(10))], .refused(eventID: "e1", refusal, call: .cancel))
            #expect(shown == snapshot(.resolved(event, outcome: .cancelled, at: after(10), remote: .refused(refusal))),
                    "\(refusal.code)")
            let (dismissed, _) = run(.idle, outbox: [pending(.cancelled, at: after(10))], .refused(eventID: "e1", refusal, call: .cancel))
            #expect(dismissed == snapshot(.idle), "\(refusal.code)")
        }
    }

    @Test func aRefusalFollowedByARestoreDoesNotRestartRetries() {
        let refusal = permanentRefusals[0]
        for saved in [countdown(.refused(refusal)), alerting(.refused(refusal))] {
            let (result, effects) = run(.idle, .restored(snapshot(saved), now: after(30)))
            #expect(result.current.canFallBackToDirectCall || result.current == saved)
            #expect(!effects.contains { if case .arm = $0 { true } else if case .alertNowRemote = $0 { true } else { false } })
        }
        let (late, lateEffects) = run(.idle, .restored(snapshot(countdown(.refused(refusal))), now: after(600)))
        #expect(late.current == alerting(.refused(refusal)))
        #expect(!lateEffects.contains { if case .arm = $0 { true } else { false } })
    }
}

/// Finding 3: nobody in the circle.
@Suite struct EmptyCircle {
    private let lonely = Input.trigger(.fallDetected, id: "e1", at: t0, location: here, hasCircle: false)
    private let lonelyEvent = EmergencyEvent(id: "e1", kind: .fallDetected, triggeredAt: t0, location: here)

    @Test func countdownRunsButNothingIsSent() {
        let (result, effects) = run(.idle, lonely)
        #expect(result.current == .countdown(lonelyEvent, deadline: deadline, remote: .noCircle))
        #expect(result.current.hasNobodyToAlert)
        #expect(effects == [.persist(result), .scheduleDeadlineNotification(at: deadline)])
    }

    @Test func alertingSendsNothingAndOffersNoDirectCall() {
        for input in [Input.deadlineReached(at: deadline), .alertNow(at: after(5))] {
            let (result, effects) = run(.idle, lonely, input)
            #expect(result.current.hasNobodyToAlert)
            #expect(!result.current.canFallBackToDirectCall)
            #expect(!effects.contains { if case .arm = $0 { true } else if case .alertNowRemote = $0 { true } else { false } })
            #expect(!effects.contains { if case .startLocationTracking = $0 { true } else { false } })
        }
    }

    @Test func resolvingSendsNothingAndQueuesNothing() {
        let (result, effects) = run(.idle, lonely, .userIsOK(at: after(10)))
        #expect(result == snapshot(.resolved(lonelyEvent, outcome: .cancelled, at: after(10), remote: .noCircle)))
        #expect(!effects.contains { if case .cancelRemote = $0 { true } else { false } })
        #expect(effects.contains(.archive(EmergencyRecord(event: lonelyEvent, outcome: .cancelled, resolvedAt: after(10),
                                                          attempts: []))))
    }

    @Test func noRetryIsEverScheduled() {
        let (_, effects) = run(.idle, lonely, .armFailed(eventID: "e1", reason: "x"),
                               .dispatchFailed(eventID: "e1", reason: "x", call: .alertNow), .retryDue(eventID: "e1", at: after(5)),
                               .connectivityRestored(at: after(6)), .deadlineReached(at: deadline),
                               .armFailed(eventID: "e1", reason: "x"), .markSafe(at: after(70)))
        #expect(!effects.contains { if case .retryDispatch = $0 { true } else { false } })
        #expect(!effects.contains { if case .arm = $0 { true } else { false } })
        #expect(!effects.contains { if case .resolveRemote = $0 { true } else { false } })
    }

    @Test func restoreAfterTheDeadlineStillSendsNothing() {
        let saved = snapshot(.countdown(lonelyEvent, deadline: deadline, remote: .noCircle))
        let (result, effects) = run(.idle, .restored(saved, now: after(600)))
        #expect(result.current.hasNobodyToAlert)
        #expect(effects == [.persist(result), .cancelNotifications])
    }
}

@Suite struct ArmFailure {
    @Test func failureRetriesWithBackoffAndStaysInCountdown() {
        let (result, effects) = run(countdown(), .armFailed(eventID: "e1", reason: "offline"))
        #expect(result.current == countdown(.failing(attempts: 1, reason: "offline")))
        #expect(effects.contains(.retryDispatch(eventID: "e1", after: .seconds(2))))
    }

    @Test func retryDueResendsArm() {
        let (_, effects) = run(countdown(.failing(attempts: 1, reason: "offline")), .retryDue(eventID: "e1", at: after(3)))
        #expect(effects == [.arm(ArmRequest(event: event, deadline: deadline))])
    }

    @Test func backoffGrowsAndCaps() {
        #expect((1...7).map(EmergencyMachine.retryDelay(afterFailures:)) ==
                [.seconds(2), .seconds(4), .seconds(8), .seconds(16), .seconds(30), .seconds(30), .seconds(30)])
        let (result, effects) = run(countdown(.failing(attempts: 4, reason: "a")), .armFailed(eventID: "e1", reason: "b"))
        #expect(result.current == countdown(.failing(attempts: 5, reason: "b")))
        #expect(effects.contains(.retryDispatch(eventID: "e1", after: .seconds(30))))
    }

    @Test func recoveryBeforeTheDeadline() {
        let (result, _) = run(countdown(), .armFailed(eventID: "e1", reason: "offline"),
                              .retryDue(eventID: "e1", at: after(3)), .armed(eventID: "e1"), .deadlineReached(at: deadline))
        #expect(result.current == alerting(.confirmed))
        #expect(!result.current.canFallBackToDirectCall)
    }

    @Test func stillOfflineAtTheDeadlineOffersTheDirectCallAndKeepsTrying() {
        let failing = RemoteStatus.failing(attempts: 3, reason: "offline")
        let (first, effects) = run(countdown(failing), .deadlineReached(at: deadline))
        #expect(first.current == alerting(failing))
        #expect(first.current.canFallBackToDirectCall)
        #expect(!first.current.hasNobodyToAlert)
        #expect(effects.contains(.arm(ArmRequest(event: event, deadline: deadline))))

        let (later, retry) = run(first.current, .armFailed(eventID: "e1", reason: "offline"),
                                 .retryDue(eventID: "e1", at: after(80)))
        #expect(later.current == alerting(.failing(attempts: 4, reason: "offline")))
        #expect(retry.contains(.retryDispatch(eventID: "e1", after: .seconds(16))))
        #expect(retry.last == .arm(ArmRequest(event: event, deadline: deadline)))

        #expect(!run(later.current, .armed(eventID: "e1")).0.current.canFallBackToDirectCall)
    }

    @Test func alertNowFailureIsRetriedAsArmWithTheEarlierDeadline() {
        let (result, effects) = run(countdown(.confirmed), .alertNow(at: after(10)),
                                    .dispatchFailed(eventID: "e1", reason: "timeout", call: .alertNow), .retryDue(eventID: "e1", at: after(12)))
        #expect(result.current == alerting(.failing(attempts: 1, reason: "timeout"), since: after(10)))
        #expect(effects.last == .arm(ArmRequest(event: event, deadline: after(10))))
    }

    @Test func retryDueWithoutAFailureDoesNothing() {
        #expect(run(countdown(.confirmed), .retryDue(eventID: "e1", at: after(3))).1.isEmpty)
    }

    @Test func answersAboutAnotherEventAreIgnored() {
        for input: Input in [.armed(eventID: "old"), .armFailed(eventID: "old", reason: "x"),
                             .retryDue(eventID: "old", at: t0), .attemptsUpdated(eventID: "old", [], at: t0),
                             .refused(eventID: "old", alreadyAlerting, call: .cancel), .resolutionDelivered(eventID: "old", call: .cancel)] {
            #expect(run(countdown(), input) == (snapshot(countdown()), []))
        }
    }
}

@Suite struct Alerting {
    @Test func attemptsUpdateAndConfirm() {
        let attempts = [ContactAttempt(contactID: "c1", status: .reached, updatedAt: after(70)),
                        ContactAttempt(contactID: "c2", status: .failed(reason: "No answer"), updatedAt: after(70))]
        let (result, _) = run(alerting(.failing(attempts: 1, reason: "x")),
                              .attemptsUpdated(eventID: "e1", attempts, at: after(70)))
        #expect(result.current == alerting(.confirmed, attempts: attempts))
    }

    @Test func markSafeTellsTheCircleAndArchivesTheAttempts() {
        let attempts = [ContactAttempt(contactID: "c1", status: .reached, updatedAt: after(70))]
        let (result, effects) = run(alerting(.confirmed, attempts: attempts), .markSafe(at: after(90)))
        let saved = record(.markedSafe, at: after(90), attempts: attempts)
        #expect(result == snapshot(.resolved(event, outcome: .markedSafe, at: after(90), remote: .pending),
                                   [PendingResolution(record: saved)]))
        #expect(effects == [.persist(result), .resolveRemote(eventID: "e1", .markedSafe), .cancelNotifications,
                            .stopLocationTracking, .archive(saved)])
    }

    @Test func alertNowAndDeadlineDoNothingOnceAlerting() {
        #expect(run(alerting(.confirmed), .alertNow(at: after(70)), .deadlineReached(at: after(80))).1.isEmpty)
    }
}

@Suite struct Resolved {
    @Test func dismissReturnsToIdle() {
        let confirmed = EmergencyState.resolved(event, outcome: .markedSafe, at: after(90), remote: .confirmed)
        #expect(run(confirmed, .dismiss) == (snapshot(.idle), [.persist(snapshot(.idle))]))
    }

    @Test func cancellingIsOnlyPossibleInTheCountdown() {
        #expect(run(.idle, .userIsOK(at: t0), .alertNow(at: t0), .markSafe(at: t0), .dismiss) == (snapshot(.idle), []))
    }
}

@Suite struct Restore {
    @Test func beforeTheDeadlineResumesTheCountdown() {
        let (result, effects) = run(.idle, .restored(snapshot(countdown(.confirmed)), now: after(30)))
        #expect(result.current == countdown(.confirmed))
        #expect(effects == [.persist(result), .scheduleDeadlineNotification(at: deadline), .startLocationTracking])
    }

    @Test func beforeTheDeadlineUnarmedArmsAgain() {
        let (_, effects) = run(.idle, .restored(snapshot(countdown(.failing(attempts: 2, reason: "x"))), now: after(30)))
        #expect(effects.contains(.arm(ArmRequest(event: event, deadline: deadline))))
    }

    @Test func afterTheDeadlineGoesStraightToAlerting() {
        let (result, effects) = run(.idle, .restored(snapshot(countdown(.confirmed)), now: after(600)))
        #expect(result.current == alerting(.confirmed))
        #expect(effects == [.persist(result), .cancelNotifications, .startLocationTracking])
    }

    @Test func afterTheDeadlineUnarmedArmsForNowAndOffersTheDirectCall() {
        let (result, effects) = run(.idle, .restored(snapshot(countdown(.pending)), now: after(600)))
        #expect(result.current.canFallBackToDirectCall)
        #expect(effects.contains(.arm(ArmRequest(event: event, deadline: deadline))))
    }

    @Test func alertingResumesTrackingAndRetries() {
        let (result, effects) = run(.idle, .restored(snapshot(alerting(.failing(attempts: 1, reason: "x"))), now: after(600)))
        #expect(result.current == alerting(.failing(attempts: 1, reason: "x")))
        #expect(effects.contains(.startLocationTracking))
        #expect(effects.contains(.arm(ArmRequest(event: event, deadline: deadline))))
    }

    @Test func aResolvedScreenIsNotShownAgain() {
        let resolved = EmergencyState.resolved(event, outcome: .cancelled, at: after(10), remote: .confirmed)
        #expect(run(.idle, .restored(snapshot(resolved), now: after(600))) == (snapshot(.idle), []))
    }

    @Test func restoreIsOnlyAcceptedFromAnEmptyMachine() {
        #expect(run(countdown(), .restored(snapshot(alerting(.confirmed)), now: after(600))) == (snapshot(countdown()), []))
    }

    @Test func snapshotSurvivesJSON() throws {
        for state in [EmergencyState.idle, countdown(.failing(attempts: 2, reason: "offline")), countdown(.noCircle),
                      alerting(.confirmed, attempts: [ContactAttempt(contactID: "c", status: .failed(reason: "busy"),
                                                                     updatedAt: after(61.25))]),
                      .resolved(event, outcome: .markedSafe, at: after(99.5), remote: .pending)] {
            let value = snapshot(state, [pending(.cancelled, at: after(12.5), failures: 2)])
            let data = try JSONEncoder().encode(value)
            #expect(try JSONDecoder().decode(EmergencySnapshot.self, from: data) == value)
        }
    }
}

/// Finding 4.
@Suite struct LocalEmergencyNumber {
    @Test(arguments: [
        ("US", "911"), ("CA", "911"), ("MX", "911"), ("DE", "112"), ("FR", "112"), ("ie", "112"), ("GB", "999"),
        ("AU", "000"), ("NZ", "111"), ("IN", "112"), ("JP", "119"), ("KR", "119"), ("CN", "120"), ("BR", "192"),
    ])
    func knownRegions(region: String, number: String) {
        #expect(EmergencyNumber.forRegion(region) == number)
    }

    @Test func unknownOrMissingRegionIs112() {
        #expect(EmergencyNumber.forRegion("ZZ") == "112")
        #expect(EmergencyNumber.forRegion("") == "112")
        #expect(EmergencyNumber.forRegion(nil) == "112")
    }
}

/// The resolved screen says only what the backend has confirmed.
@Suite struct Delivery {
    private func resolvedDelivery(_ state: EmergencyState, _ inputs: Input...) -> ResolutionDelivery? {
        var snapshot = EmergencySnapshot(current: state)
        for input in inputs { snapshot = machine.reduce(snapshot, input).snapshot }
        return snapshot.current.resolutionDelivery
    }

    @Test func onlyAResolvedEmergencyHasADelivery() {
        #expect(EmergencyState.idle.resolutionDelivery == nil)
        #expect(countdown(.confirmed).resolutionDelivery == nil)
        #expect(alerting(.confirmed).resolutionDelivery == nil)
    }

    @Test func aCancelIsSendingThenDelivered() {
        #expect(resolvedDelivery(countdown(.confirmed), .userIsOK(at: after(10))) == .sending)
        #expect(resolvedDelivery(countdown(.confirmed), .userIsOK(at: after(10)), .resolutionDelivered(eventID: "e1", call: .cancel))
                == .delivered)
    }

    @Test func aFailingAllClearIsRetryingUntilDelivered() {
        let failed = [Input.markSafe(at: after(90)), .dispatchFailed(eventID: "e1", reason: "offline", call: .resolve),
                      .retryDue(eventID: "e1", at: after(92)), .dispatchFailed(eventID: "e1", reason: "offline", call: .resolve)]
        var snapshot = EmergencySnapshot(current: alerting(.confirmed))
        for input in failed { snapshot = machine.reduce(snapshot, input).snapshot }
        #expect(snapshot.current.resolutionDelivery == .retrying(attempts: 2))
        #expect(snapshot.outbox.map(\.delivery) == [.retrying(attempts: 2)])
        snapshot = machine.reduce(snapshot, .resolutionDelivered(eventID: "e1", call: .resolve)).snapshot
        #expect(snapshot.current.resolutionDelivery == .delivered)
        #expect(snapshot.outbox.isEmpty)
    }

    @Test func aRefusalIsKeptWithItsReason() {
        let ended = Refusal(code: Refusal.alreadyEnded, message: "No contact was reached, so there is nobody to tell.")
        #expect(resolvedDelivery(alerting(.confirmed), .markSafe(at: after(90)), .refused(eventID: "e1", ended, call: .resolve))
                == .refused(ended))
    }

    @Test func aCancelWithNobodyInTheCircleWasNeverNeeded() {
        let lonely = Input.trigger(.fallDetected, id: "e1", at: t0, location: nil, hasCircle: false)
        #expect(resolvedDelivery(.idle, lonely, .userIsOK(at: after(10))) == .notNeeded)
    }

    @Test func aFreshOutboxEntryIsSending() {
        #expect(pending(.cancelled, at: after(10)).delivery == .sending)
        #expect(pending(.cancelled, at: after(10), failures: 3).delivery == .retrying(attempts: 3))
    }
}

/// The circle sees only the location the backend acknowledged.
@Suite struct Shared {
    private func fix(_ seconds: TimeInterval) -> Coordinate {
        Coordinate(latitude: 51.5, longitude: -0.12, accuracy: 8, timestamp: after(seconds))
    }
    private func ack(_ id: String = "e1", fix seconds: TimeInterval, at: TimeInterval) -> SharedLocation {
        SharedLocation(eventID: id, coordinate: fix(seconds), acknowledgedAt: after(at))
    }

    @Test func anAcknowledgementForTheActiveEmergencyIsShared() {
        #expect(SharedLocation.after(ack(fix: 1, at: 2), current: nil, activeEventID: "e1") == ack(fix: 1, at: 2))
    }

    @Test func aNewerFixReplacesAnOlderOne() {
        #expect(SharedLocation.after(ack(fix: 5, at: 6), current: ack(fix: 1, at: 2), activeEventID: "e1")
                == ack(fix: 5, at: 6))
    }

    @Test func aLateAcknowledgementOfAnOlderFixDoesNotReplaceANewerOne() {
        #expect(SharedLocation.after(ack(fix: 1, at: 9), current: ack(fix: 5, at: 6), activeEventID: "e1")
                == ack(fix: 5, at: 6))
    }

    @Test func anotherEmergencysAcknowledgementIsIgnored() {
        #expect(SharedLocation.after(ack("old", fix: 9, at: 9), current: ack(fix: 1, at: 2), activeEventID: "e1")
                == ack(fix: 1, at: 2))
        #expect(SharedLocation.after(ack("old", fix: 9, at: 9), current: nil, activeEventID: "e1") == nil)
    }

    @Test func nothingIsSharedOnceTheEmergencyEnds() {
        #expect(SharedLocation.after(ack(fix: 9, at: 9), current: ack(fix: 1, at: 2), activeEventID: nil) == nil)
    }
}

@Suite struct AlertNowDuringASlowArm {
    private let machine = EmergencyMachine(countdown: 60)
    private let start = Date(timeIntervalSince1970: 1_000)

    /// A countdown whose first arm is still in flight, then "Alert now" five seconds in.
    private func alertingWhileTheFirstArmIsInFlight() -> (EmergencySnapshot, deadline: Date, since: Date) {
        var snapshot = EmergencySnapshot()
        snapshot = machine.reduce(snapshot, .trigger(.fallDetected, id: "e", at: start, location: nil, hasCircle: true)).snapshot
        let since = start.addingTimeInterval(5)
        snapshot = machine.reduce(snapshot, .alertNow(at: since)).snapshot
        return (snapshot, start.addingTimeInterval(60), since)
    }

    @Test func theFirstArmsLateAnswerDoesNotConfirmAlerting() {
        let (snapshot, deadline, _) = alertingWhileTheFirstArmIsInFlight()
        let next = machine.reduce(snapshot, .armed(eventID: "e", deadline: deadline)).snapshot
        #expect(next.current.canFallBackToDirectCall, "the backend still holds the old deadline")
        #expect(next == snapshot)
    }

    @Test func theAnswerToTheArmSentForNowConfirmsIt() {
        let (snapshot, _, since) = alertingWhileTheFirstArmIsInFlight()
        let next = machine.reduce(snapshot, .armed(eventID: "e", deadline: since)).snapshot
        #expect(!next.current.canFallBackToDirectCall)
    }

    @Test func aFailedAcceleratedArmIsRetriedEvenAfterTheFirstArmAnswered() {
        let (snapshot, deadline, _) = alertingWhileTheFirstArmIsInFlight()
        let afterStale = machine.reduce(snapshot, .armed(eventID: "e", deadline: deadline)).snapshot
        let (next, effects) = machine.reduce(afterStale, .armFailed(eventID: "e", reason: "offline"))
        #expect(next.current.canFallBackToDirectCall)
        #expect(effects.contains { if case .retryDispatch = $0 { true } else { false } })
    }

    @Test func everyAttemptFailingOffersTheDirectCallEvenWhenTheBackendConfirmed() {
        let (snapshot, _, since) = alertingWhileTheFirstArmIsInFlight()
        var next = machine.reduce(snapshot, .armed(eventID: "e", deadline: since)).snapshot
        let failed = [ContactAttempt(contactID: "a", status: .failed(reason: "No answer."), updatedAt: since),
                      ContactAttempt(contactID: "b", status: .failed(reason: "No answer."), updatedAt: since)]
        next = machine.reduce(next, .attemptsUpdated(eventID: "e", failed, at: since)).snapshot
        #expect(next.current.automatedAlertsFailed)
        #expect(next.current.canFallBackToDirectCall)
        let mixed = [failed[0], ContactAttempt(contactID: "b", status: .texted, updatedAt: since)]
        next = machine.reduce(next, .attemptsUpdated(eventID: "e", mixed, at: since)).snapshot
        #expect(!next.current.canFallBackToDirectCall)
    }
}
