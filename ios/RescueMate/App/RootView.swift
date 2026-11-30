import SwiftUI
import RescueMateCore

/// The one Eclipse behind everything, the flow onboarding → sign in → setup → tabs, and the emergency
/// layer above the tabs whenever the machine is not idle (a layer, not a sheet, so the Eclipse can morph
/// from Guard into the countdown).
struct RootView: View {
    /// What covers the flow. Its changes drive the one morph between Guard and the emergency screens.
    private enum Layer: Equatable { case incoming, countdown, alerting }

    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let showsGallery: Bool
    /// The sign-in flow, presented over an emergency that waits for its account.
    @State private var isSigningIn = false
    /// The sign-in sheet's own Eclipse, separate from the one behind the emergency.
    @State private var sheetEclipse = EclipseController()

    var body: some View {
        ZStack {
            EclipseBackground()
                .ignoresSafeArea()
            if showsGallery {
                DesignSystemGallery()
            } else {
                // A hand-off, not a cross-fade: the screen behind leaves first and quickly, the Eclipse
                // carries the move by growing or shrinking, and the next screen's chrome arrives after
                // a beat. Nothing scales; two screens are never legible at once.
                flow
                    .opacity(isCovered ? 0 : 1)
                    .animation(isCovered ? leaving : arriving, value: isCovered)
                    .allowsHitTesting(!isCovered)
                    .accessibilityHidden(isCovered)
                if let layer {
                    // Keyed by layer so countdown to alerting is a hand-off too, never a cross-fade.
                    emergencyLayer(layer)
                        .safeAreaInset(edge: .top, spacing: 0) {
                            if let notice = model.accountNotice {
                                AccountNoticeCard(notice: notice) { isSigningIn = true }
                            }
                        }
                        // Keyed by layer so countdown to alerting is a hand-off too, never a cross-fade.
                        .id(layer)
                        .transition(.handOff(reduceMotion: reduceMotion))
                }
            }
        }
        .animation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion), value: layer)
        // Signing in from above an emergency: the flow behind it is covered and stays out of reach. The sheet
        // closes when the notice changes, so the owner returning ends it and an account turned away reads why.
        // It has its own Eclipse: sign-in's hero never takes the emergency's Eclipse, which keeps its state
        // and its countdown pulse behind the sheet.
        .sheet(isPresented: $isSigningIn) {
            SignInView()
                .background { EclipseBackground().ignoresSafeArea() }
                .environment(model)
                .environment(sheetEclipse)
        }
        .onChange(of: model.accountNotice) { isSigningIn = false }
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

    private var leaving: Animation { Motion.resolved(Motion.press, reduceMotion: reduceMotion) }
    private var arriving: Animation {
        Motion.resolved(Motion.fluid.delay(Motion.handOffDelay), reduceMotion: reduceMotion)
    }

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
