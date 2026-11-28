import SwiftUI
import RescueMateCore

/// The one Eclipse behind everything, the flow onboarding → sign in → setup → tabs, and the emergency
/// layer above the tabs whenever the machine is not idle (a layer, not a sheet, so the Eclipse can morph
/// from Guard into the countdown).
struct RootView: View {
    /// What covers the flow. Its changes drive the one morph between Guard and the emergency screens.
    private enum Layer: Equatable { case incoming, countdown, alerting }

    /// How far the chrome behind recedes while the emergency layer takes over, and how far the layer
    /// starts beyond its resting size, so the two read as one move with the Eclipse's own morph.
    private static let recededScale: CGFloat = 0.96
    private static let arrivingScale: CGFloat = 1.04

    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
                    .scaleEffect(isCovered && !reduceMotion ? Self.recededScale : 1)
                    .allowsHitTesting(!isCovered)
                    .accessibilityHidden(isCovered)
                if let layer {
                    emergencyLayer(layer)
                        .transition(reduceMotion
                            ? .opacity : .opacity.combined(with: .scale(scale: Self.arrivingScale)))
                }
            }
        }
        // Reduce Motion: an opacity-only cross-fade, no scaling.
        .animation(Motion.resolved(Motion.morph, reduceMotion: reduceMotion), value: layer)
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

    private var isCovered: Bool { layer != nil }

    private var layer: Layer? {
        switch model.emergency.state {
        case .idle: model.incomingAlert == nil ? nil : .incoming
        case .countdown, .resolved(_, .cancelled, _, _): .countdown
        case .alerting, .resolved(_, .markedSafe, _, _): .alerting
        }
    }

    @ViewBuilder private func emergencyLayer(_ layer: Layer) -> some View {
        switch layer {
        case .incoming: if let alert = model.incomingAlert { IncomingAlertView(alert: alert) }
        case .countdown: CountdownView()
        case .alerting: AlertingView()
        }
    }
}
