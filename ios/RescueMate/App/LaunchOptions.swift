import SwiftUI
import RescueMateCore

/// A state the app can open straight into, for screenshots, UI tests and previews: `-screen <rawValue>`.
enum DemoScreen: String, CaseIterable {
    case onboarding, signin, setup
    case `guard`, guardPaused = "guard-paused", guardAttention = "guard-attention"
    case countdown, alerting, incoming, incomingSafe = "incoming-safe"
    case circle, assist, you, location, gallery
}

/// Launch arguments. `-demo` runs on the preview environment with the sample persona; `-screen <name>`
/// opens a `DemoScreen` (and implies `-demo`). Both are honoured only in Debug builds or with `-demo`,
/// so a Release build never reaches preview data by accident.
struct LaunchOptions {
    var isDemo: Bool
    var screen: DemoScreen?
    private var resolution: String?
    /// `-attention`: the preview persona has open readiness items on any screen (for example setup's finish).
    var wantsAttention = false

    init(arguments: [String]) {
        let screen = arguments.firstIndex(of: "-screen").flatMap { index in
            arguments.indices.contains(index + 1) ? DemoScreen(rawValue: arguments[index + 1]) : nil
        }
        wantsAttention = arguments.contains("-attention")
        #if DEBUG
        isDemo = arguments.contains("-demo") || screen != nil
        self.screen = screen
        #else
        isDemo = arguments.contains("-demo")
        self.screen = isDemo ? screen : nil
        #endif
        if self.screen == .alerting || self.screen == .countdown,
           let index = arguments.firstIndex(of: "-resolve"), arguments.indices.contains(index + 1) {
            resolution = arguments[index + 1]
        }
    }

    func environment() -> AppEnvironment {
        guard isDemo else { return .live() }
        return .preview(signedIn: screen != .signin && screen != .onboarding,
                        attention: screen == .guardAttention || wantsAttention,
                        allClearPartiallyFails: screen == .alerting && resolution == "partial")
    }

    /// Opens directly into the resolved state for a demo and overrides the resolution copy.
    var demoDelivery: ResolutionDelivery? {
        switch resolution {
        case "sending": .sending
        case "delivered": .delivered
        case "partial" where screen == .alerting: .delivered
        case "not-needed": .notNeeded
        case "retrying": .retrying(attempts: 2)
        case "refused": .refused(Refusal(code: "rate-limited", message: "Too many alerts were sent from this account. Try again in a few minutes."))
        case "already-ended": .refused(Refusal(code: Refusal.alreadyEnded, message: "This alert had already ended."))
        case "not-found": .refused(Refusal(code: Refusal.notFound, message: "This alert wasn't found."))
        default: nil
        }
    }
}

enum ResolvedDemo {
    static let delivery = LaunchOptions(arguments: ProcessInfo.processInfo.arguments).demoDelivery
}

extension AppModel {
    /// Puts the app into `screen`. Called once the saved data is loaded.
    func open(_ screen: DemoScreen) {
        switch screen {
        case .onboarding: update { $0.hasSeenOnboarding = false }
        case .signin: break // The preview environment starts signed out.
        case .setup: update { $0.isSetupComplete = false }
        case .guard, .guardAttention, .gallery: selectedTab = .guard
        case .guardPaused: setProtection(false)
        case .countdown: emergency.triggerSOS()
        case .alerting:
            emergency.triggerSOS()
            emergency.alertNow()
        case .incoming: incomingAlert = PreviewPersona.incomingAlert()
        case .incomingSafe:
            // The sender marked themselves safe while the alert was open: the details they shared are gone.
            var alert = PreviewPersona.incomingAlert()
            alert.medical = nil
            alert.isResolved = true
            incomingAlert = alert
        case .circle: selectedTab = .circle
        case .assist: selectedTab = .assist
        case .you: selectedTab = .you
        case .location:
            selectedTab = .guard
            guardPath = [.liveLocation]
        }
    }
}

extension View {
    /// Wraps a feature view in a running preview app: `#Preview { GuardView().previewApp(.guard) }`.
    func previewApp(_ screen: DemoScreen? = nil) -> some View {
        PreviewApp(screen: screen) { self }
    }
}

private struct PreviewApp<Content: View>: View {
    @State private var model: AppModel
    @State private var eclipse = EclipseController()
    private let content: Content

    init(screen: DemoScreen?, @ViewBuilder content: () -> Content) {
        _model = State(initialValue: AppModel(env: .preview(signedIn: screen != .signin && screen != .onboarding,
                                                            attention: screen == .guardAttention),
                                              screen: screen))
        self.content = content()
    }

    var body: some View {
        ZStack {
            EclipseBackground().ignoresSafeArea()
            content
        }
        .environment(model)
        .environment(eclipse)
        .preferredColorScheme(.dark)
        .task { await model.start() }
    }
}
