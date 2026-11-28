import Foundation
import Testing
import RescueMateCore
@testable import RescueMate

@MainActor
@Suite struct Launch {
    @Test func noArgumentsIsLive() {
        let options = LaunchOptions(arguments: ["RescueMate"])
        #expect(!options.isDemo)
        #expect(options.screen == nil)
    }

    @Test func screenImpliesDemoInDebug() {
        let options = LaunchOptions(arguments: ["RescueMate", "-screen", "guard-attention"])
        #expect(options.isDemo)
        #expect(options.screen == .guardAttention)
    }

    @Test func unknownScreenIsIgnored() {
        #expect(LaunchOptions(arguments: ["RescueMate", "-screen", "nowhere"]).screen == nil)
        #expect(LaunchOptions(arguments: ["RescueMate", "-screen"]).screen == nil)
    }

    @Test func everyScreenHasAName() {
        #expect(DemoScreen.allCases.map(\.rawValue) == [
            "onboarding", "signin", "setup", "guard", "guard-paused", "guard-attention", "countdown", "alerting",
            "incoming", "circle", "assist", "you", "location", "gallery",
        ])
    }
}

@MainActor
@Suite struct Readiness {
    @Test func attentionShowsWhatIsMissingWithItsFix() async {
        let model = AppModel(env: .preview(attention: true))
        await model.start()
        let fixes = Dictionary(uniqueKeysWithValues: model.readiness.map { ($0.id, $0.fix) })
        #expect(fixes[.location] == .openSettings)
        #expect(fixes[.notifications] == .openSettings)
        #expect(fixes[.noContacts] == nil, "the persona has a circle")
    }

    @Test func aFreshInstallAsksForACircle() async {
        var env = AppEnvironment.preview()
        env.initialSnapshot = AppSnapshot(hasSeenOnboarding: true)
        let model = AppModel(env: env)
        await model.start()
        #expect(model.readiness.first?.id == .noContacts)
        #expect(model.readiness.first?.fix == .addContact)
    }
}

@MainActor
@Suite struct Coordinator {
    /// Waits up to a second for `condition`.
    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<100 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    @Test func aCountdownSavedBeforeADeadlineThatHasPassedRestoresAsAlerting() async {
        var env = AppEnvironment.preview()
        let event = EmergencyEvent(id: "e1", kind: .fallDetected, triggeredAt: .now.addingTimeInterval(-600), location: nil)
        env.initialSnapshot.emergency = .countdown(event, deadline: event.triggeredAt.addingTimeInterval(60), remote: .confirmed)
        let model = AppModel(env: env)
        await model.start()
        #expect(await eventually {
            if case .alerting(let restored, _, _, _) = model.emergency.state { restored.id == "e1" } else { false }
        })
    }

    @Test func imOKDuringTheCountdownCancelsAndIsKeptInHistory() async {
        let model = AppModel(env: .preview())
        await model.start()
        model.emergency.triggerSOS()
        #expect(await eventually { if case .countdown = model.emergency.state { true } else { false } })
        model.emergency.imOK()
        #expect(await eventually {
            if case .resolved(_, .cancelled, _, .confirmed) = model.emergency.state { true } else { false }
        })
        #expect(model.data.history.first?.outcome == .cancelled)
        model.emergency.dismiss()
        #expect(await eventually { model.emergency.state.isIdle })
    }
}
