import SwiftUI

/// The app-wide state of the Eclipse (DESIGN.md §1). Screens set it; one background renders it.
enum EclipseState: Equatable, Sendable {
    /// A wide arc rising from the bottom edge.
    case horizon
    /// Onboarding and sign-in: the ticked orb high on the screen, breathing slowly, words below it.
    case hero
    /// Home with protection on. The pulse ring beats at `heartRate` (and the heartbeat line runs) only when a
    /// sensor is delivering readings; nil breathes once every 5 s with no line.
    case guarding(heartRate: Double?)
    /// Home with protection on and a readiness item open: the amber orb, same heart-rate rules.
    case attention(heartRate: Double?)
    /// Home with protection off.
    case paused
    /// SOS is being held. `progress` runs 0...1 and lights the rim ticks.
    case charging(progress: Double)
    /// Phase 1: the user has time to say they are OK. The lit ticks are the time left, read from the same
    /// absolute deadline as the numerals.
    case countdown(start: Date, deadline: Date)
    /// Phase 2: contacts are being alerted.
    case alerting
    /// A cancelled or marked-safe screen. `confirmed` (the cancel or all-clear was delivered or was not
    /// needed) turns the ticks and pulse ring green; otherwise they stay neutral.
    case safe(confirmed: Bool)
    /// Assist. `level` is the current audio level, 0...1.
    case voice(level: Double)
    /// Every other screen: a low arc under the bottom edge.
    case ambient
}

/// Owns the one Eclipse. Injected at the app root with `.environment`.
///
/// Screens claim the Eclipse while they are on screen. The most recent claim wins, and when it is
/// released the one beneath takes over again, so a pushed screen or the emergency layer can take the
/// Eclipse from the screen under it and hand it back.
@Observable
final class EclipseController {
    var state: EclipseState = .horizon
    /// Increments on every `pulse()`; the renderer fires one shockwave per change.
    private(set) var pulseCount = 0
    @ObservationIgnored private var claims: [(id: UUID, state: EclipseState)] = []

    func pulse() { pulseCount += 1 }

    /// Puts `id`'s claim on top (adding it if new) and shows its state.
    func claim(_ id: UUID, _ state: EclipseState) {
        claims.removeAll { $0.id == id }
        claims.append((id, state))
        self.state = state
    }

    /// Changes the state of an existing claim; only the top claim is shown.
    func update(_ id: UUID, _ state: EclipseState) {
        guard let index = claims.firstIndex(where: { $0.id == id }) else { return }
        claims[index].state = state
        if index == claims.count - 1 { self.state = state }
    }

    func release(_ id: UUID) {
        claims.removeAll { $0.id == id }
        if let top = claims.last { state = top.state }
    }
}

/// Single source of truth for full-screen Eclipse orb positions and sizes (DESIGN.md §1, §4).
/// Shared between `EclipseBackground` and foreground controls (`SOSCore`, `CountdownNumerals`)
/// so foreground rings and numerals coincide with the corona on every iPhone size.
nonisolated enum EclipseGeometry {
    static let guardCenterX: Double = 0.50
    /// A little above the middle of the upper half, so a needs-attention banner, both tiles and the circle card
    /// fit between the orb and the tab bar on a 402 pt phone.
    static let guardCenterY: Double = 0.36
    static let guardDiameterInWidth: Double = 0.52

    static let countdownCenterX: Double = 0.50
    static let countdownCenterY: Double = 0.42
    static let countdownDiameterInWidth: Double = 0.86

    static let alertingCenterX: Double = 0.50
    /// Where the bottom of the alerting disc sits, as a fraction of the screen height: the disc is a
    /// bright cap cropped by the top edge, and content starts below it.
    static let alertingRimBottomY: Double = 0.13
    static let alertingDiameterInWidth: Double = 0.92

    static let heroCenterX: Double = 0.50
    static let heroCenterY: Double = 0.26
    static let heroDiameterInWidth: Double = 0.48

    /// Hero orb diameter and centre in full-screen points, for laying words out below its rim.
    static func heroOrbDiameter(in screenSize: CGSize) -> CGFloat {
        screenSize.width * heroDiameterInWidth
    }

    static func heroOrbCenter(in screenSize: CGSize) -> CGPoint {
        CGPoint(x: screenSize.width * heroCenterX, y: screenSize.height * heroCenterY)
    }

    static let voiceCenterX: Double = 0.50
    /// High enough that Assist's intro card, privacy line included, fits whole above the composer on a
    /// 402 × 874 phone at the default text size.
    static let voiceCenterY: Double = 0.33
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
    @State private var id = UUID()
    let state: EclipseState
    let isActive: Bool

    func body(content: Content) -> some View {
        content
            .onAppear {
                if isActive { controller.claim(id, state) }
            }
            .onDisappear { controller.release(id) }
            .onChange(of: state) { _, new in
                controller.update(id, new)
            }
            .onChange(of: isActive) { _, active in
                if active { controller.claim(id, state) } else { controller.release(id) }
            }
    }
}
