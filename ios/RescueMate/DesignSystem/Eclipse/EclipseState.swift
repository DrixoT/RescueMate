import SwiftUI

/// The app-wide state of the Eclipse (DESIGN.md §1). Screens set it; one background renders it.
enum EclipseState: Equatable, Sendable {
    /// Onboarding and sign-in: a wide arc rising from the bottom edge.
    case horizon
    /// Home with protection on. The corona breathes at `heartRate` beats per minute when known.
    case guarding(heartRate: Double?)
    /// Home with protection off.
    case paused
    /// SOS is being held. `progress` runs 0...1.
    case charging(progress: Double)
    /// Phase 1: the user has time to say they are OK.
    case countdown
    /// Phase 2: contacts are being alerted.
    case alerting
    /// Assist. `level` is the current audio level, 0...1.
    case voice(level: Double)
    /// Every other screen: a low arc under the bottom edge.
    case ambient
}

/// Owns the one Eclipse. Injected at the app root with `.environment`.
@Observable
final class EclipseController {
    var state: EclipseState = .horizon
    /// Increments on every `pulse()`; the renderer fires one shockwave per change.
    private(set) var pulseCount = 0

    func pulse() { pulseCount += 1 }
}

extension View {
    /// Sets the Eclipse state while this view is on screen.
    func eclipse(_ state: EclipseState) -> some View {
        modifier(EclipseStateModifier(state: state))
    }
}

private struct EclipseStateModifier: ViewModifier {
    @Environment(EclipseController.self) private var controller
    let state: EclipseState

    func body(content: Content) -> some View {
        content
            .onAppear { controller.state = state }
            .onChange(of: state) { _, new in controller.state = new }
    }
}
