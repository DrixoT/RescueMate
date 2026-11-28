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

/// Single source of truth for full-screen Eclipse orb positions and sizes (DESIGN.md §1, §4).
/// Shared between `EclipseBackground` and foreground controls (`SOSCore`, `CountdownNumerals`)
/// so foreground rings and numerals coincide with the corona on every iPhone size.
nonisolated enum EclipseGeometry {
    static let guardCenterX: Double = 0.50
    static let guardCenterY: Double = 0.40
    static let guardDiameterInWidth: Double = 0.52

    static let countdownCenterX: Double = 0.50
    static let countdownCenterY: Double = 0.42
    static let countdownDiameterInWidth: Double = 0.86

    static let alertingCenterX: Double = 0.50
    static let alertingCenterY: Double = 0.40
    static let alertingDiameterInWidth: Double = 0.92

    static let voiceCenterX: Double = 0.50
    static let voiceCenterY: Double = 0.38
    static let voiceDiameterInWidth: Double = 0.44

    /// Guard orb diameter in points, honouring the 200 pt minimum SOS hit target.
    static func guardOrbDiameter(in screenSize: CGSize) -> CGFloat {
        max(screenSize.width * guardDiameterInWidth, Metrics.sosMinDiameter)
    }

    /// Guard orb radius as a fraction of screen width (used by the shader morph target).
    static func guardRadiusInWidth(for screenWidth: CGFloat) -> Double {
        guard screenWidth > 0 else { return guardDiameterInWidth / 2.0 }
        let diameter = max(screenWidth * guardDiameterInWidth, Metrics.sosMinDiameter)
        return Double(diameter / (2.0 * screenWidth))
    }

    /// Guard orb centre in full-screen coordinates (ignoring safe areas).
    static func guardOrbCenter(in screenSize: CGSize) -> CGPoint {
        CGPoint(x: screenSize.width * guardCenterX, y: screenSize.height * guardCenterY)
    }

    /// Countdown orb diameter in points.
    static func countdownOrbDiameter(in screenSize: CGSize) -> CGFloat {
        screenSize.width * countdownDiameterInWidth
    }

    /// Countdown orb centre in full-screen coordinates (ignoring safe areas).
    static func countdownOrbCenter(in screenSize: CGSize) -> CGPoint {
        CGPoint(x: screenSize.width * countdownCenterX, y: screenSize.height * countdownCenterY)
    }
}

extension View {
    /// Sets the Eclipse state while this view is on screen.
    func eclipse(_ state: EclipseState) -> some View {
        modifier(EclipseStateModifier(state: state, isActive: true))
    }

    /// Sets the Eclipse state only while `isActive` is true, preventing covered tabs from
    /// overwriting an active emergency or pushed destination.
    func eclipse(_ state: EclipseState, isActive: Bool) -> some View {
        modifier(EclipseStateModifier(state: state, isActive: isActive))
    }
}

private struct EclipseStateModifier: ViewModifier {
    @Environment(EclipseController.self) private var controller
    let state: EclipseState
    let isActive: Bool

    func body(content: Content) -> some View {
        content
            .onAppear {
                if isActive { controller.state = state }
            }
            .onChange(of: state) { _, new in
                if isActive { controller.state = new }
            }
            .onChange(of: isActive) { _, active in
                if active { controller.state = state }
            }
    }
}
