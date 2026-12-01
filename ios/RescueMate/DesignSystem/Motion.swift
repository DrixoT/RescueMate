import SwiftUI

// MARK: - Motion Tokens (DESIGN.md §5)

enum Motion {
    // Springs (response / dampingFraction exact per DESIGN.md §5)

    /// Response 0.28, damping 0.86 — Button and row press (scale 0.97), toggles.
    static let press = Animation.spring(response: 0.28, dampingFraction: 0.86)

    /// Response 0.5, damping 0.84 — Layout changes, cards appearing, sheet content.
    static let fluid = Animation.spring(response: 0.50, dampingFraction: 0.84)

    /// Response 0.85, damping 0.78 — Eclipse shape changes, screen-to-screen hero moves.
    static let morph = Animation.spring(response: 0.85, dampingFraction: 0.78)

    /// Response 1.4, damping 0.9 — Slow arrivals: horizon rising, first appearance of Home.
    static let settle = Animation.spring(response: 1.40, dampingFraction: 0.90)

    /// Plain cross-fade substituted when Reduce Motion is enabled.
    static let reduceMotionCrossFade = Animation.easeInOut(duration: 0.22)

    /// Returns `animation` normally, or a gentle cross-fade when Reduce Motion is active.
    /// The pause between one screen's chrome leaving and the next arriving during an Eclipse morph, so
    /// the two are never on screen together.
    static let handOffDelay: Double = 0.2

    static func resolved(_ animation: Animation, reduceMotion: Bool) -> Animation {
        reduceMotion ? reduceMotionCrossFade : animation
    }

    // Durations & motion constants (kept here so zero duration literals appear in views)

    /// Scale applied on tactile button and row presses.
    static let pressScale: CGFloat = 0.97

    /// One-shot list entrance stagger delay (30 ms per DESIGN.md §5).
    static let staggerDelay: Double = 0.030

    /// One-shot list entrance vertical rise (12 pt per DESIGN.md §5).
    static let staggerRise: CGFloat = 12

    /// Required hold duration to trigger SOS (DESIGN.md §6).
    static let sosHoldDuration: TimeInterval = 1.5

    /// Continuous Core Haptics ramp duration ceiling (slightly exceeds hold duration).
    static let sosRampMaxDuration: TimeInterval = 2.5

    /// High-frequency tick interval for finger-driven SOS hold tracking (~60 Hz).
    static let sosTickInterval: TimeInterval = 1.0 / 60.0

    /// Default breathing period when heart rate is unavailable (5 s per DESIGN.md §1).
    static let defaultBreathPeriod: Double = 5.0

    /// Live status dot pulse half-cycle duration.
    static let statusPulseDuration: Double = 1.0

    /// Wordmark outer arc full rotation period.
    static let wordmarkOrbitDuration: Double = 4.0

    /// Shockwave expansion duration in seconds (matches website `uPulse / 1.3`).
    static let shockwaveDuration: Double = 1.3

    /// How far inside a second boundary the countdown reads its time left, so floating-point error at the
    /// boundary never shows the previous second.
    static let countdownBoundaryEpsilon: TimeInterval = 0.001

    /// Countdown pulse cadence (1 s per DESIGN.md §1).
    static let countdownPulseInterval: TimeInterval = 1.0

    /// Minimum spacing between shockwave triggers so manual and automatic pulses never double-fire.
    static let pulseDeduplicationWindow: TimeInterval = 0.45

    /// Normal and Low Power Mode frame intervals for the Eclipse shader.
    static let eclipseFrameInterval: TimeInterval = 1.0 / 60.0
    static let eclipseLowPowerFrameInterval: TimeInterval = 1.0 / 30.0

    /// Still-frame timestamp used when Reduce Motion is enabled.
    static let reducedMotionFrozenTime: Double = 12.0

    /// Apple rubber-banding damping constant for soft drag boundaries.
    static let rubberBandConstant: CGFloat = 0.55

    /// Gap between heavy impact and warning notification when SOS triggers.
    static let sosHapticFollowUpDelay: Duration = .milliseconds(90)

    /// The `fluid` spring as numbers, for the shader's own clock (the hold's charge falling back).
    static let fluidResponse: Double = 0.50
    static let fluidDamping: Double = 0.84

    /// Where a value released from `from` sits after `elapsed` seconds on the `fluid` spring toward zero.
    /// Closed-form underdamped spring, so the Eclipse can evaluate it per frame without SwiftUI state.
    static func fluidRelease(from: Double, elapsed: Double) -> Double {
        guard elapsed > 0 else { return from }
        let omega = 2 * Double.pi / fluidResponse
        let zeta = fluidDamping
        let omegaD = omega * (1 - zeta * zeta).squareRoot()
        let decay = exp(-zeta * omega * elapsed)
        let value = from * decay * (cos(omegaD * elapsed) + (zeta * omega / omegaD) * sin(omegaD * elapsed))
        return abs(value) < 0.001 ? 0 : value
    }

    /// How long `fluidRelease` takes to settle, after which the renderer stops evaluating it.
    static let fluidSettleDuration: Double = 1.2

    /// Pulse ring: one ring per heartbeat when a sensor is delivering, else one per breath.
    static let pulseRingBreathPeriod: Double = 5.0

    /// Parallax: how far the starfield moves against the tilt, and how quickly the rest pose follows.
    static let parallaxTravel: CGFloat = 10
    static let parallaxSmoothing: Double = 0.12
    static let parallaxRestFollow: Double = 0.004
    static let parallaxUpdateInterval: TimeInterval = 1.0 / 30.0

    /// Computes Apple's progressive rubber-band displacement past a boundary.
    static func rubberBand(overshoot: CGFloat, dimension: CGFloat) -> CGFloat {
        guard dimension > 0 else { return 0 }
        let c = rubberBandConstant
        return (overshoot * dimension * c) / (dimension + c * abs(overshoot))
    }
}

// MARK: - Hand-off (DESIGN.md §5)

extension AnyTransition {
    /// The emergency flow's only screen-to-screen transition: what leaves goes first and fast, what arrives
    /// comes a beat later, so two screens are never legible at once while the Eclipse carries the move.
    static func handOff(reduceMotion: Bool) -> AnyTransition {
        .asymmetric(
            insertion: .opacity.animation(
                Motion.resolved(Motion.fluid.delay(Motion.handOffDelay), reduceMotion: reduceMotion)
            ),
            removal: .opacity.animation(Motion.resolved(Motion.press, reduceMotion: reduceMotion))
        )
    }
}

// MARK: - One-Shot Stagger Reveal (DESIGN.md §5)

/// Reveals list items once on appearance with a 30 ms stagger and 12 pt rise. Never loops on scroll.
struct StaggerRevealModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasRevealed = false

    let index: Int

    func body(content: Content) -> some View {
        content
            .opacity(hasRevealed || reduceMotion ? 1 : 0)
            .offset(y: hasRevealed || reduceMotion ? 0 : Motion.staggerRise)
            .onAppear {
                guard !hasRevealed else { return }
                let animation = Motion.resolved(
                    Motion.fluid.delay(Double(max(0, index)) * Motion.staggerDelay),
                    reduceMotion: reduceMotion
                )
                withAnimation(animation) {
                    hasRevealed = true
                }
            }
    }
}

extension View {
    /// Applies the one-shot 30 ms staggered entrance from `DESIGN.md` §5.
    func staggerReveal(index: Int) -> some View {
        modifier(StaggerRevealModifier(index: index))
    }
}
