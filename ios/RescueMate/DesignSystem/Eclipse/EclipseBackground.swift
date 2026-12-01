import Combine
import CoreMotion
import SwiftUI

// MARK: - EclipseBackground (DESIGN.md §1)

/// Full-screen living Metal background driven by a single `EclipseController` from the environment.
/// Placed once at the app root. Shape, hue, ticks and rings morph on `Motion.morph` springs; the live
/// signals (the finger on SOS, the time left, the heartbeat, the voice, the tilt) drive it per frame.
struct EclipseBackground: View {
    @Environment(EclipseController.self) private var controller
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.scenePhase) private var scenePhase

    @State private var isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var hasSettledIntro = false
    @State private var startDate = Date()
    @State private var lastPulseDate: Date?
    /// Where the hold's charge was when the finger let go (or the countdown took over), and when.
    @State private var chargeRelease: ChargeRelease?
    @State private var parallax = EclipseParallax()

    private var powerStatePublisher: NotificationCenter.Publisher {
        NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
    }

    private var isCountdownActive: Bool {
        if case .countdown = controller.state, !reduceMotion, scenePhase == .active { return true }
        return false
    }

    private var parallaxRuns: Bool {
        scenePhase == .active && !reduceMotion && !isLowPowerMode
    }

    private var signals: EclipseSignals {
        EclipseSignals(
            state: controller.state,
            chargeRelease: chargeRelease,
            highContrast: contrast == .increased
        )
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let target = EclipseMorphParameters.target(
                for: controller.state,
                in: size,
                introSettled: hasSettledIntro || reduceMotion
            )

            Group {
                if reduceMotion {
                    // Reduce Motion: a still frame per state, cross-fading on change. The hold still lights
                    // its ticks and the countdown's ticks still go out, once a second.
                    EclipseShaderCanvas(
                        size: size,
                        morph: target,
                        signals: signals,
                        startDate: startDate,
                        lastPulseDate: nil,
                        isLowPowerMode: isLowPowerMode,
                        reduceMotion: true,
                        isActive: scenePhase == .active,
                        parallax: nil
                    )
                    .id(controller.state.reduceMotionKey)
                    .transition(.opacity)
                    .animation(Motion.reduceMotionCrossFade, value: controller.state.reduceMotionKey)
                } else {
                    EclipseMorphCanvas(
                        size: size,
                        morph: target,
                        signals: signals,
                        startDate: startDate,
                        lastPulseDate: lastPulseDate,
                        isLowPowerMode: isLowPowerMode,
                        isActive: scenePhase == .active,
                        parallax: parallaxRuns ? parallax : nil
                    )
                    .animation(
                        hasSettledIntro ? Motion.morph : Motion.settle,
                        value: target
                    )
                }
            }
            .frame(width: size.width, height: size.height)
        }
        .background(Color.rm.void)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            if !hasSettledIntro {
                withAnimation(Motion.resolved(Motion.settle, reduceMotion: reduceMotion)) {
                    hasSettledIntro = true
                }
            }
        }
        .onChange(of: controller.state.chargeProgress) { old, new in
            // Letting go springs the charge back from where it was. A completed hold hands straight over to the
            // countdown, whose own energy takes over: a released charge on top of it would flare.
            if case .countdown = controller.state {
                chargeRelease = nil
            } else if new == 0, old > 0 {
                chargeRelease = ChargeRelease(from: old, at: Date())
            } else if new > 0 {
                chargeRelease = nil
            }
        }
        .onChange(of: controller.pulseCount) { _, _ in
            guard !reduceMotion else { return }
            lastPulseDate = Date()
        }
        .onChange(of: parallaxRuns, initial: true) { _, runs in
            parallax.setRunning(runs)
        }
        .onReceive(powerStatePublisher) { _ in
            isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        .task(id: isCountdownActive) {
            guard isCountdownActive else { return }
            while !Task.isCancelled {
                let now = Date()
                let shouldPulse: Bool
                if let last = lastPulseDate {
                    shouldPulse = now.timeIntervalSince(last) >= Motion.pulseDeduplicationWindow
                } else {
                    shouldPulse = true
                }
                if shouldPulse {
                    lastPulseDate = now
                }
                try? await Task.sleep(for: .seconds(Motion.countdownPulseInterval))
            }
        }
    }
}

// MARK: - Live Signals

nonisolated struct ChargeRelease: Equatable, Sendable {
    let from: Double
    let at: Date
}

/// The per-frame inputs that bypass the morph springs, so they track their source with no lag.
struct EclipseSignals: Equatable {
    let state: EclipseState
    let chargeRelease: ChargeRelease?
    let highContrast: Bool

    /// The hold's charge: live while held, then falling back on the `fluid` spring.
    func charge(at now: Date) -> Double {
        let live = state.chargeProgress
        if live > 0 { return live }
        guard let release = chargeRelease else { return 0 }
        let elapsed = now.timeIntervalSince(release.at)
        guard elapsed < Motion.fluidSettleDuration else { return 0 }
        return max(0, Motion.fluidRelease(from: release.from, elapsed: elapsed))
    }

    /// The countdown's time left as a fraction of its length, in whole seconds like the numerals.
    func timeLeft(at now: Date) -> Double {
        guard case .countdown(let start, let deadline) = state else { return 0 }
        let total = max(1, deadline.timeIntervalSince(start).rounded())
        let remaining = max(0, ceil(deadline.timeIntervalSince(now)))
        return min(1, remaining / total)
    }

    /// Seconds per measured heartbeat, only while a sensor is delivering readings.
    var beatPeriod: Double? {
        switch state {
        case .guarding(let bpm?), .attention(let bpm?):
            guard bpm > 0 else { return nil }
            return 60.0 / min(max(bpm, 40), 200)
        default:
            return nil
        }
    }

    /// The pulse ring's period: a heartbeat when measured, else one slow breath.
    var ringPeriod: Double? {
        if let beatPeriod { return beatPeriod }
        switch state {
        case .guarding, .attention, .safe, .hero: return Motion.pulseRingBreathPeriod
        default: return nil
        }
    }

    var voiceLevel: Double {
        if case .voice(let level) = state { return min(max(level, 0), 1) }
        return 0
    }

    /// How hot the lit ticks run: ember through the countdown, pink with an ember lead while charging.
    var litHeat: Double {
        if case .countdown = state { return 0.55 }
        return 0
    }
}

// MARK: - Parallax

/// Reads the phone's tilt by polling device motion once per rendered frame; nothing is published, so the
/// shader's own clock is the only thing that redraws. The rest pose slowly follows the hand, so only a
/// change of tilt moves the stars.
@MainActor
final class EclipseParallax {
    private let manager = CMMotionManager()
    private var rest: SIMD2<Double>?
    private var smoothed = SIMD2<Double>(0, 0)

    func setRunning(_ running: Bool) {
        guard manager.isDeviceMotionAvailable else { return }
        if running {
            guard !manager.isDeviceMotionActive else { return }
            manager.deviceMotionUpdateInterval = Motion.parallaxUpdateInterval
            manager.startDeviceMotionUpdates()
        } else {
            manager.stopDeviceMotionUpdates()
            rest = nil
            smoothed = .zero
        }
    }

    /// The starfield offset in points for this frame.
    func offset() -> CGSize {
        guard let gravity = manager.deviceMotion?.gravity else { return .zero }
        let now = SIMD2(gravity.x, gravity.y)
        var base = rest ?? now
        base += (now - base) * Motion.parallaxRestFollow
        rest = base
        let tilt = (now - base).clamped(lowerBound: SIMD2(repeating: -0.5), upperBound: SIMD2(repeating: 0.5)) / 0.5
        smoothed += (tilt - smoothed) * Motion.parallaxSmoothing
        return CGSize(
            width: -smoothed.x * Motion.parallaxTravel,
            height: smoothed.y * Motion.parallaxTravel
        )
    }
}

// MARK: - Animatable Spring Bridge

/// Animates every geometric, energy and hue parameter on real SwiftUI springs so transitions between
/// states are interruptible and keep their momentum.
private struct EclipseMorphCanvas: View, Animatable {
    let size: CGSize
    var morph: EclipseMorphParameters
    let signals: EclipseSignals
    let startDate: Date
    let lastPulseDate: Date?
    let isLowPowerMode: Bool
    let isActive: Bool
    let parallax: EclipseParallax?

    nonisolated var animatableData: EclipseMorphParameters {
        get { morph }
        set { morph = newValue }
    }

    var body: some View {
        EclipseShaderCanvas(
            size: size,
            morph: morph,
            signals: signals,
            startDate: startDate,
            lastPulseDate: lastPulseDate,
            isLowPowerMode: isLowPowerMode,
            reduceMotion: false,
            isActive: isActive,
            parallax: parallax
        )
    }
}

// MARK: - Shader Host

private struct EclipseShaderCanvas: View {
    let size: CGSize
    let morph: EclipseMorphParameters
    let signals: EclipseSignals
    let startDate: Date
    let lastPulseDate: Date?
    let isLowPowerMode: Bool
    let reduceMotion: Bool
    let isActive: Bool
    let parallax: EclipseParallax?

    private var frameInterval: TimeInterval {
        if reduceMotion { return Motion.countdownPulseInterval }
        return isLowPowerMode ? Motion.eclipseLowPowerFrameInterval : Motion.eclipseFrameInterval
    }

    /// Under Reduce Motion the frame is still; only a countdown needs the clock (its ticks go out).
    private var isPaused: Bool {
        guard isActive else { return true }
        if reduceMotion, case .countdown = signals.state { return false }
        return reduceMotion
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: frameInterval, paused: isPaused)) { context in
            let now = context.date
            let elapsed = reduceMotion
                ? Motion.reducedMotionFrozenTime
                : max(0, now.timeIntervalSince(startDate))

            // The orb swells a little with each heartbeat (or breath) while guarding.
            let breathWave: Double = {
                guard !reduceMotion, let period = signals.beatPeriod ?? breathOnlyPeriod, period > 0 else { return 0 }
                return sin((elapsed / period) * 2.0 * .pi)
            }()

            let radiusScale = 1.0 + breathWave * 0.018
            let centerPoint = CGPoint(x: morph.centerX * size.width, y: morph.centerY * size.height)
            let radiusSize = CGSize(
                width: max(1, morph.radiusXInWidth * size.width * radiusScale),
                height: max(1, morph.radiusYInWidth * size.width * radiusScale)
            )

            // Charging and voice inputs bypass the morph springs for instant tactile response.
            let charge = signals.charge(at: now)
            let chargeEnergy = charge * 1.45
                        let chargeCorona = charge * 0.55
            let chargeEmber = max(0, (charge - 0.7) / 0.3) * 0.35

            let voice = signals.voiceLevel
            let totalEnergy = max(0, morph.baseEnergy + chargeEnergy + voice * 0.45)
            // The disc stays a clean dark field; only the voice lights its interior, a little.
            let totalFill = min(1.0, max(0, morph.baseFill + voice * 0.3))
            let totalCorona = max(0, (morph.baseCorona + chargeCorona + voice * 0.2) * (1.0 + breathWave * 0.12))
            let totalEmber = min(1.0, max(0, morph.emberMix + chargeEmber))

            let pulseAge: Float = {
                guard !reduceMotion, let pulseDate = lastPulseDate else { return -1 }
                let age = now.timeIntervalSince(pulseDate)
                guard age >= 0, age <= Motion.shockwaveDuration else { return -1 }
                return Float(age)
            }()

            let ringPhase: Float = {
                guard !reduceMotion, let period = signals.ringPeriod, morph.ringStrength > 0.001 else { return -1 }
                return Float((elapsed / period).truncatingRemainder(dividingBy: 1))
            }()
            let beatPhase: Float = {
                guard !reduceMotion, let period = signals.beatPeriod else { return -1 }
                return Float((elapsed / period).truncatingRemainder(dividingBy: 1))
            }()

            let litTicks = max(charge, signals.timeLeft(at: now))
            let idleTickAlpha = signals.highContrast ? max(morph.tickAlpha, morph.tickAlpha > 0 ? 0.6 : 0) : morph.tickAlpha
            let drift = parallax?.offset() ?? .zero

            Color.rm.void
                .colorEffect(
                    ShaderLibrary.eclipseShader(
                        .float2(Float(size.width), Float(size.height)),
                        .float(Float(elapsed)),
                        .float2(Float(centerPoint.x), Float(centerPoint.y)),
                        .float2(Float(radiusSize.width), Float(radiusSize.height)),
                        // Damped audio: the voice moves the rim and the plasma, it does not flood the screen.
                        .float4(Float(totalEnergy), Float(totalFill), Float(voice * 0.3), Float(totalCorona)),
                        .float4(pulseAge, Float(totalEmber), isLowPowerMode ? 0 : 1, reduceMotion ? 0 : 1),
                        .float4(Float(morph.tintR), Float(morph.tintG), Float(morph.tintB), Float(morph.tintMix)),
                        .float4(Float(litTicks), Float(idleTickAlpha), Float(morph.tickTint), Float(signals.litHeat)),
                        .float4(ringPhase, Float(morph.ringStrength), beatPhase, Float(morph.traceStrength)),
                        .float2(Float(drift.width), Float(drift.height))
                    )
                )
        }
    }

    /// Guarding with no sensor still breathes, slowly; nothing else does.
    private var breathOnlyPeriod: Double? {
        switch signals.state {
        case .guarding, .attention: Motion.defaultBreathPeriod
        default: nil
        }
    }
}

// MARK: - Morph Target Mapping (DESIGN.md §1)

/// The state hues as linear RGB for the shader, matching `RescueMateColors`.
nonisolated enum EclipseHue {
    static let pink = SIMD3<Double>(1.0, 0.0, 92.0 / 255.0)
    static let amber = SIMD3<Double>(1.0, 176.0 / 255.0, 32.0 / 255.0)
    static let signal = SIMD3<Double>(0.0, 1.0, 157.0 / 255.0)
}

/// Everything about the Eclipse that springs between states. Stored as one SIMD vector so the spring math
/// stays one line per operation.
nonisolated struct EclipseMorphParameters: Equatable, Sendable, VectorArithmetic {
    private var v: SIMD16<Double>

    var centerX: Double { v[0] }
    var centerY: Double { v[1] }
    /// Radii as fractions of view width so circular orbs stay circular on every iPhone.
    var radiusXInWidth: Double { v[2] }
    var radiusYInWidth: Double { v[3] }
    var baseEnergy: Double { v[4] }
    var baseFill: Double { v[5] }
    var baseCorona: Double { v[6] }
    var emberMix: Double { v[7] }
    var tintR: Double { v[8] }
    var tintG: Double { v[9] }
    var tintB: Double { v[10] }
    /// How far the corona takes the state hue (amber needs attention).
    var tintMix: Double { v[11] }
    /// Alpha of the unlit rim ticks.
    var tickAlpha: Double { v[12] }
    /// How far unlit ticks and the pulse ring take the state hue (green when confirmed safe).
    var tickTint: Double { v[13] }
    var ringStrength: Double { v[14] }
    /// The heartbeat line; above zero only while a sensor is delivering readings.
    var traceStrength: Double { v[15] }

    private init(_ v: SIMD16<Double>) { self.v = v }

    init(
        centerX: Double, centerY: Double, radiusXInWidth: Double, radiusYInWidth: Double,
        baseEnergy: Double, baseFill: Double, baseCorona: Double, emberMix: Double,
        hue: SIMD3<Double> = EclipseHue.pink, tintMix: Double = 0,
        tickAlpha: Double = 0, tickTint: Double = 0, ringStrength: Double = 0, traceStrength: Double = 0
    ) {
        v = SIMD16(
            centerX, centerY, radiusXInWidth, radiusYInWidth,
            baseEnergy, baseFill, baseCorona, emberMix,
            hue.x, hue.y, hue.z, tintMix,
            tickAlpha, tickTint, ringStrength, traceStrength
        )
    }

    static let zero = EclipseMorphParameters(SIMD16(repeating: 0))
    static func + (lhs: Self, rhs: Self) -> Self { Self(lhs.v + rhs.v) }
    static func - (lhs: Self, rhs: Self) -> Self { Self(lhs.v - rhs.v) }
    mutating func scale(by rhs: Double) { v *= rhs }
    var magnitudeSquared: Double { (v * v).sum() }

    /// Maps every `EclipseState` to normalized screen-relative targets matching `DESIGN.md` §1.
    static func target(
        for state: EclipseState,
        in size: CGSize,
        introSettled: Bool
    ) -> EclipseMorphParameters {
        let aspect = size.width > 0 ? Double(size.height / size.width) : 2.16
        let guardR = EclipseGeometry.guardRadiusInWidth(for: size.width)

        func orb(
            energy: Double, fill: Double = 0, corona: Double, ember: Double = 0,
            hue: SIMD3<Double> = EclipseHue.pink, tintMix: Double = 0,
            ticks: Double, tickTint: Double = 0, ring: Double = 0, trace: Double = 0
        ) -> EclipseMorphParameters {
            EclipseMorphParameters(
                centerX: EclipseGeometry.guardCenterX, centerY: EclipseGeometry.guardCenterY,
                radiusXInWidth: guardR, radiusYInWidth: guardR,
                baseEnergy: energy, baseFill: fill, baseCorona: corona, emberMix: ember,
                hue: hue, tintMix: tintMix,
                tickAlpha: ticks, tickTint: tickTint, ringStrength: ring, traceStrength: trace
            )
        }

        switch state {
        case .horizon:
            // Wide arc rising from the bottom edge (mobile horizon crest near 74% height), ticks on its crest.
            let ryInHeight = 0.34
            let centerY = introSettled ? (0.74 + ryInHeight) : (1.38 + ryInHeight)
            return EclipseMorphParameters(
                centerX: 0.50, centerY: centerY,
                radiusXInWidth: 1.05, radiusYInWidth: ryInHeight * aspect,
                baseEnergy: 0.14, baseFill: 0.0, baseCorona: 1.35, emberMix: 0.0,
                tickAlpha: 0.22
            )

        case .hero:
            // The ticked orb high on the screen; it rises into place on first appearance.
            let r = EclipseGeometry.heroDiameterInWidth / 2.0
            return EclipseMorphParameters(
                centerX: EclipseGeometry.heroCenterX,
                centerY: introSettled ? EclipseGeometry.heroCenterY : EclipseGeometry.heroCenterY + 0.12,
                radiusXInWidth: r, radiusYInWidth: r,
                baseEnergy: 0.2, baseFill: 0.0, baseCorona: 1.15, emberMix: 0.0,
                tickAlpha: 0.24, ringStrength: 0.35
            )

        case .guarding(let heartRate):
            // Bright corona; the pulse ring beats; the heartbeat line only with live readings.
            return orb(energy: 0.28, corona: 1.15, ticks: 0.24, ring: 0.4, trace: heartRate == nil ? 0 : 1)

        case .attention(let heartRate):
            return orb(
                energy: 0.2, corona: 1.0, hue: EclipseHue.amber, tintMix: 1,
                ticks: 0.24, tickTint: 0.6, ring: 0.35, trace: heartRate == nil ? 0 : 1
            )

        case .paused:
            return orb(energy: 0, corona: 0.30, ticks: 0.12)

        case .charging:
            // Energy, plasma and the lit ticks come straight from the finger, without spring lag.
            return orb(energy: 0.28, corona: 1.15, ticks: 0.24)

        case .countdown:
            // Orb grows to 86% of width; interior plasma at 60%; 1 Hz shockwave; ticks are the time left.
            let r = EclipseGeometry.countdownDiameterInWidth / 2.0
            return EclipseMorphParameters(
                centerX: EclipseGeometry.countdownCenterX, centerY: EclipseGeometry.countdownCenterY,
                radiusXInWidth: r, radiusYInWidth: r,
                baseEnergy: 0.95, baseFill: 0.0, baseCorona: 1.3, emberMix: 0.2,
                tickAlpha: 0.14
            )

        case .alerting:
            // A white-hot cap cropped by the top edge: steady high energy, no pulses, no ticks, and the
            // content below it stays clear of the bright rim.
            let r = EclipseGeometry.alertingDiameterInWidth / 2.0
            return EclipseMorphParameters(
                centerX: EclipseGeometry.alertingCenterX,
                centerY: EclipseGeometry.alertingRimBottomY - r / aspect,
                radiusXInWidth: r, radiusYInWidth: r,
                baseEnergy: 1.2, baseFill: 0.0, baseCorona: 1.25, emberMix: 1.0
            )

        case .safe(let confirmed):
            // Calm and low. Confirmed: the whole Eclipse goes green and breathes. Not yet: a quiet pink ring
            // with neutral ticks and no pulse, so the two can never be mistaken for each other.
            return confirmed
                ? orb(energy: 0, corona: 0.55, hue: EclipseHue.signal, tintMix: 0.9,
                      ticks: 0.5, tickTint: 1, ring: 0.3)
                : orb(energy: 0, corona: 0.45, ticks: 0.18)

        case .voice:
            // Orb, diameter 44% of width; corona and plasma follow live audio level.
            let r = EclipseGeometry.voiceDiameterInWidth / 2.0
            return EclipseMorphParameters(
                centerX: EclipseGeometry.voiceCenterX, centerY: EclipseGeometry.voiceCenterY,
                radiusXInWidth: r, radiusYInWidth: r,
                baseEnergy: 0.22, baseFill: 0.0, baseCorona: 0.95, emberMix: 0.0,
                tickAlpha: 0.14
            )

        case .ambient:
            // Low arc just under the bottom edge, 45% brightness, barely moving: only its haze shows,
            // so the tab bar's glass is never flooded by the rim.
            let ryInHeight = 0.28
            return EclipseMorphParameters(
                centerX: 0.50, centerY: 1.06 + ryInHeight,
                radiusXInWidth: 1.15, radiusYInWidth: ryInHeight * aspect,
                baseEnergy: 0.02, baseFill: 0.0, baseCorona: 0.40, emberMix: 0.0
            )
        }
    }
}

extension EclipseState {
    /// The hold's progress while charging, else zero.
    nonisolated var chargeProgress: Double {
        if case .charging(let progress) = self { return min(max(progress, 0), 1) }
        return 0
    }

    /// Stable identity key for Reduce Motion cross-fades across states.
    fileprivate var reduceMotionKey: String {
        switch self {
        case .horizon: "horizon"
        case .hero: "hero"
        case .guarding: "guarding"
        case .attention: "attention"
        case .paused: "paused"
        case .charging: "charging"
        case .countdown: "countdown"
        case .alerting: "alerting"
        case .safe(let confirmed): confirmed ? "safe-confirmed" : "safe"
        case .voice: "voice"
        case .ambient: "ambient"
        }
    }
}

#Preview("Eclipse: Guarding") {
    let controller = EclipseController()
    controller.state = .guarding(heartRate: 72)
    return ZStack {
        EclipseBackground()
    }
    .environment(controller)
    .preferredColorScheme(.dark)
}
