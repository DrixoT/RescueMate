import Combine
import SwiftUI

// MARK: - EclipseBackground (DESIGN.md §1)

/// Full-screen living Metal background driven by a single `EclipseController` from the environment.
/// Placed once at the app root. Morphs smoothly across all eight states via `Motion.morph` springs.
struct EclipseBackground: View {
    @Environment(EclipseController.self) private var controller
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    @State private var isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var hasSettledIntro = false
    @State private var startDate = Date()
    @State private var lastPulseDate: Date?

    private var powerStatePublisher: NotificationCenter.Publisher {
        NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
    }

    private var isCountdownActive: Bool {
        controller.state == .countdown && !reduceMotion && scenePhase == .active
    }

    private var liveChargeProgress: Double {
        if case .charging(let progress) = controller.state {
            return min(max(progress, 0), 1)
        }
        return 0
    }

    private var liveVoiceLevel: Double {
        if case .voice(let level) = controller.state {
            return min(max(level, 0), 1)
        }
        return 0
    }

    private var breathPeriod: Double? {
        guard !reduceMotion else { return nil }
        if case .guarding(let heartRate) = controller.state {
            if let bpm = heartRate, bpm > 0 {
                let clampedBPM = min(max(bpm, 40), 200)
                return 60.0 / clampedBPM
            }
            return Motion.defaultBreathPeriod
        }
        return nil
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
                    // Reduce Motion: static still frame per state, cross-fading cleanly on change.
                    EclipseShaderCanvas(
                        size: size,
                        morph: target,
                        liveChargeProgress: liveChargeProgress,
                        liveVoiceLevel: liveVoiceLevel,
                        breathPeriod: nil,
                        startDate: startDate,
                        lastPulseDate: nil,
                        isLowPowerMode: isLowPowerMode,
                        reduceMotion: true,
                        isActive: false
                    )
                    .id(controller.state.reduceMotionKey)
                    .transition(.opacity)
                    .animation(Motion.reduceMotionCrossFade, value: controller.state.reduceMotionKey)
                } else {
                    EclipseMorphCanvas(
                        size: size,
                        morph: target,
                        liveChargeProgress: liveChargeProgress,
                        liveVoiceLevel: liveVoiceLevel,
                        breathPeriod: breathPeriod,
                        startDate: startDate,
                        lastPulseDate: lastPulseDate,
                        isLowPowerMode: isLowPowerMode,
                        isActive: scenePhase == .active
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
        .onChange(of: controller.pulseCount) { _, _ in
            guard !reduceMotion else { return }
            lastPulseDate = Date()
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

// MARK: - Animatable Spring Bridge

/// Animates all Eclipse geometric and energy parameters on real SwiftUI springs
/// so transitions between states are interruptible and preserve momentum.
private struct EclipseMorphCanvas: View, Animatable {
    let size: CGSize
    var morph: EclipseMorphParameters
    let liveChargeProgress: Double
    let liveVoiceLevel: Double
    let breathPeriod: Double?
    let startDate: Date
    let lastPulseDate: Date?
    let isLowPowerMode: Bool
    let isActive: Bool

    nonisolated var animatableData: EclipseMorphParameters {
        get { morph }
        set { morph = newValue }
    }

    var body: some View {
        EclipseShaderCanvas(
            size: size,
            morph: morph,
            liveChargeProgress: liveChargeProgress,
            liveVoiceLevel: liveVoiceLevel,
            breathPeriod: breathPeriod,
            startDate: startDate,
            lastPulseDate: lastPulseDate,
            isLowPowerMode: isLowPowerMode,
            reduceMotion: false,
            isActive: isActive
        )
    }
}

// MARK: - Shader Host

private struct EclipseShaderCanvas: View {
    let size: CGSize
    let morph: EclipseMorphParameters
    let liveChargeProgress: Double
    let liveVoiceLevel: Double
    let breathPeriod: Double?
    let startDate: Date
    let lastPulseDate: Date?
    let isLowPowerMode: Bool
    let reduceMotion: Bool
    let isActive: Bool

    private var frameInterval: TimeInterval {
        isLowPowerMode ? Motion.eclipseLowPowerFrameInterval : Motion.eclipseFrameInterval
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: frameInterval, paused: reduceMotion || !isActive)) { context in
            let now = context.date
            let elapsed = reduceMotion
                ? Motion.reducedMotionFrozenTime
                : max(0, now.timeIntervalSince(startDate))

            // Heart-rate or 5 s breathing modulation in `.guarding`.
            let breathWave: Double = {
                guard let period = breathPeriod, period > 0 else { return 0 }
                return sin((elapsed / period) * 2.0 * .pi)
            }()

            let radiusScale = 1.0 + breathWave * 0.022
            let centerPoint = CGPoint(
                x: morph.centerX * size.width,
                y: morph.centerY * size.height
            )
            let radiusSize = CGSize(
                width: max(1, morph.radiusXInWidth * size.width * radiusScale),
                height: max(1, morph.radiusYInWidth * size.width * radiusScale)
            )

            // Charging and voice inputs bypass morph spring lag for instant tactile response.
            let chargeEnergy = liveChargeProgress * 1.45
            let chargeFill = liveChargeProgress * 0.85
            let chargeCorona = liveChargeProgress * 0.55
            let chargeEmber = max(0, (liveChargeProgress - 0.7) / 0.3) * 0.35

            let voiceEnergy = liveVoiceLevel * 0.45
            let voiceFill = liveVoiceLevel * 0.5
            let voiceCorona = liveVoiceLevel * 0.2

            let totalEnergy = max(0, morph.baseEnergy + chargeEnergy + voiceEnergy)
            let totalFill = min(1.0, max(0, morph.baseFill + chargeFill + voiceFill))
            let totalCorona = max(0, (morph.baseCorona + chargeCorona + voiceCorona) * (1.0 + breathWave * 0.14))
            let totalEmber = min(1.0, max(0, morph.emberMix + chargeEmber))

            let pulseAge: Float = {
                guard !reduceMotion, let pulseDate = lastPulseDate else { return -1 }
                let age = now.timeIntervalSince(pulseDate)
                guard age >= 0, age <= Motion.shockwaveDuration else { return -1 }
                return Float(age)
            }()

            Color.rm.void
                .colorEffect(
                    ShaderLibrary.eclipseShader(
                        .float2(Float(size.width), Float(size.height)),
                        .float(Float(elapsed)),
                        .float2(Float(centerPoint.x), Float(centerPoint.y)),
                        .float2(Float(radiusSize.width), Float(radiusSize.height)),
                        .float(Float(totalEnergy)),
                        .float(Float(totalFill)),
                        // Damped: the voice moves the rim and the plasma, it does not flood the screen.
                        .float(Float(liveVoiceLevel * 0.3)),
                        .float(Float(totalCorona)),
                        .float(pulseAge),
                        .float(Float(totalEmber)),
                        .float(isLowPowerMode ? 0.0 : 1.0),
                        .float(reduceMotion ? 0.0 : 1.0)
                    )
                )
        }
    }
}

// MARK: - Morph Target Mapping (DESIGN.md §1)

nonisolated struct EclipseMorphParameters: Equatable, Sendable, VectorArithmetic {
    var centerX: Double
    var centerY: Double
    /// Radii expressed as fractions of view width so circular orbs stay circular on every iPhone.
    var radiusXInWidth: Double
    var radiusYInWidth: Double
    var baseEnergy: Double
    var baseFill: Double
    var baseCorona: Double
    var emberMix: Double

    static let zero = EclipseMorphParameters(
        centerX: 0,
        centerY: 0,
        radiusXInWidth: 0,
        radiusYInWidth: 0,
        baseEnergy: 0,
        baseFill: 0,
        baseCorona: 0,
        emberMix: 0
    )

    static func + (lhs: Self, rhs: Self) -> Self {
        Self(
            centerX: lhs.centerX + rhs.centerX,
            centerY: lhs.centerY + rhs.centerY,
            radiusXInWidth: lhs.radiusXInWidth + rhs.radiusXInWidth,
            radiusYInWidth: lhs.radiusYInWidth + rhs.radiusYInWidth,
            baseEnergy: lhs.baseEnergy + rhs.baseEnergy,
            baseFill: lhs.baseFill + rhs.baseFill,
            baseCorona: lhs.baseCorona + rhs.baseCorona,
            emberMix: lhs.emberMix + rhs.emberMix
        )
    }

    static func - (lhs: Self, rhs: Self) -> Self {
        Self(
            centerX: lhs.centerX - rhs.centerX,
            centerY: lhs.centerY - rhs.centerY,
            radiusXInWidth: lhs.radiusXInWidth - rhs.radiusXInWidth,
            radiusYInWidth: lhs.radiusYInWidth - rhs.radiusYInWidth,
            baseEnergy: lhs.baseEnergy - rhs.baseEnergy,
            baseFill: lhs.baseFill - rhs.baseFill,
            baseCorona: lhs.baseCorona - rhs.baseCorona,
            emberMix: lhs.emberMix - rhs.emberMix
        )
    }

    mutating func scale(by rhs: Double) {
        centerX *= rhs
        centerY *= rhs
        radiusXInWidth *= rhs
        radiusYInWidth *= rhs
        baseEnergy *= rhs
        baseFill *= rhs
        baseCorona *= rhs
        emberMix *= rhs
    }

    var magnitudeSquared: Double {
        centerX * centerX
            + centerY * centerY
            + radiusXInWidth * radiusXInWidth
            + radiusYInWidth * radiusYInWidth
            + baseEnergy * baseEnergy
            + baseFill * baseFill
            + baseCorona * baseCorona
            + emberMix * emberMix
    }

    /// Maps every `EclipseState` to normalized screen-relative targets matching `DESIGN.md` §1.
    static func target(
        for state: EclipseState,
        in size: CGSize,
        introSettled: Bool
    ) -> EclipseMorphParameters {
        let aspect = size.width > 0 ? Double(size.height / size.width) : 2.16

        switch state {
        case .horizon:
            // Wide arc rising from the bottom edge (mobile horizon crest near 74% height).
            let ryInHeight = 0.34
            let ryInWidth = ryInHeight * aspect
            let centerY = introSettled ? (0.74 + ryInHeight) : (1.38 + ryInHeight)
            return EclipseMorphParameters(
                centerX: 0.50,
                centerY: centerY,
                radiusXInWidth: 1.05,
                radiusYInWidth: ryInWidth,
                baseEnergy: 0.14,
                baseFill: 0.0,
                baseCorona: 1.35,
                emberMix: 0.0
            )

        case .guarding:
            // Orb, diameter 52% of width (at least 200 pt), centre at 40% of height.
            let r = EclipseGeometry.guardRadiusInWidth(for: size.width)
            return EclipseMorphParameters(
                centerX: EclipseGeometry.guardCenterX,
                centerY: EclipseGeometry.guardCenterY,
                radiusXInWidth: r,
                radiusYInWidth: r,
                baseEnergy: 0.22,
                baseFill: 0.0,
                baseCorona: 1.0,
                emberMix: 0.0
            )

        case .paused:
            // Same orb; corona at 30%, no breathing.
            let r = EclipseGeometry.guardRadiusInWidth(for: size.width)
            return EclipseMorphParameters(
                centerX: EclipseGeometry.guardCenterX,
                centerY: EclipseGeometry.guardCenterY,
                radiusXInWidth: r,
                radiusYInWidth: r,
                baseEnergy: 0.0,
                baseFill: 0.0,
                baseCorona: 0.30,
                emberMix: 0.0
            )

        case .charging:
            // Same orb; energy and interior plasma added directly from finger progress without lag.
            let r = EclipseGeometry.guardRadiusInWidth(for: size.width)
            return EclipseMorphParameters(
                centerX: EclipseGeometry.guardCenterX,
                centerY: EclipseGeometry.guardCenterY,
                radiusXInWidth: r,
                radiusYInWidth: r,
                baseEnergy: 0.22,
                baseFill: 0.0,
                baseCorona: 1.0,
                emberMix: 0.0
            )

        case .countdown:
            // Orb grows to 86% of width (radius 43%); interior plasma at 60%; 1 Hz shockwave.
            let r = EclipseGeometry.countdownDiameterInWidth / 2.0
            return EclipseMorphParameters(
                centerX: EclipseGeometry.countdownCenterX,
                centerY: EclipseGeometry.countdownCenterY,
                radiusXInWidth: r,
                radiusYInWidth: r,
                baseEnergy: 0.85,
                baseFill: 0.60,
                baseCorona: 1.25,
                emberMix: 0.15
            )

        case .alerting:
            // A white-hot cap cropped by the top edge: steady high energy, no pulses, and the
            // content below it stays clear of the bright rim.
            let r = EclipseGeometry.alertingDiameterInWidth / 2.0
            return EclipseMorphParameters(
                centerX: EclipseGeometry.alertingCenterX,
                centerY: EclipseGeometry.alertingRimBottomY - r / aspect,
                radiusXInWidth: r,
                radiusYInWidth: r,
                baseEnergy: 1.2,
                baseFill: 0.5,
                baseCorona: 1.25,
                emberMix: 1.0
            )

        case .voice:
            // Orb, diameter 44% of width (radius 22%); corona and plasma follow live audio level.
            let r = EclipseGeometry.voiceDiameterInWidth / 2.0
            return EclipseMorphParameters(
                centerX: EclipseGeometry.voiceCenterX,
                centerY: EclipseGeometry.voiceCenterY,
                radiusXInWidth: r,
                radiusYInWidth: r,
                baseEnergy: 0.22,
                baseFill: 0.16,
                baseCorona: 0.95,
                emberMix: 0.0
            )

        case .ambient:
            // Low arc just under the bottom edge, 45% brightness, barely moving: only its haze shows,
            // so the tab bar's glass is never flooded by the rim.
            let ryInHeight = 0.28
            let ryInWidth = ryInHeight * aspect
            return EclipseMorphParameters(
                centerX: 0.50,
                centerY: 1.03 + ryInHeight,
                radiusXInWidth: 1.15,
                radiusYInWidth: ryInWidth,
                baseEnergy: 0.02,
                baseFill: 0.0,
                baseCorona: 0.45,
                emberMix: 0.0
            )
        }
    }
}

private extension EclipseState {
    /// Stable identity key for Reduce Motion cross-fades across states.
    var reduceMotionKey: String {
        switch self {
        case .horizon: "horizon"
        case .guarding: "guarding"
        case .paused: "paused"
        case .charging: "charging"
        case .countdown: "countdown"
        case .alerting: "alerting"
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
