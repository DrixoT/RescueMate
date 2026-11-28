import SwiftUI
import RescueMateCore

/// The one Eclipse behind everything, the flow onboarding → sign in → setup → tabs, and the emergency
/// layer above the tabs whenever the machine is not idle (a layer, not a sheet, so the Eclipse can morph
/// from Guard into the countdown).
struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    let showsGallery: Bool

    var body: some View {
        ZStack {
            EclipseBackground()
                .ignoresSafeArea()
            if showsGallery {
                DesignSystemGallery()
            } else {
                flow
                    .opacity(isCovered ? 0 : 1)
                    .allowsHitTesting(!isCovered)
                    .accessibilityHidden(isCovered)
                emergencyLayer
            }
        }
        .task { await model.start() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await model.sceneBecameActive() } }
        }
    }

    @ViewBuilder private var flow: some View {
        switch model.phase {
        case .loading: Color.clear
        case .onboarding: OnboardingView()
        case .signIn: SignInView()
        case .setup: SetupView()
        case .main: MainTabs()
        }
    }

    private var isCovered: Bool { !model.emergency.state.isIdle || model.incomingAlert != nil }

    @ViewBuilder private var emergencyLayer: some View {
        switch model.emergency.state {
        case .idle:
            if let alert = model.incomingAlert { IncomingAlertView(alert: alert) }
        case .countdown, .resolved(_, .cancelled, _, _):
            CountdownView()
        case .alerting, .resolved(_, .markedSafe, _, _):
            AlertingView()
        }
    }
}
