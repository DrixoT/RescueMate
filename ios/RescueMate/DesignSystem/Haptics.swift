import CoreHaptics
import UIKit

/// Multimodal haptic feedback for every moment defined in `DESIGN.md` §5.
/// Fails silently on hardware without haptic support (including Simulator).
@MainActor
final class Haptics {
    static let shared = Haptics()

    private var engine: CHHapticEngine?
    private var rampPlayer: (any CHHapticAdvancedPatternPlayer)?
    private var isRamping = false

    private let heavyImpact = UIImpactFeedbackGenerator(style: .heavy)
    private let softImpact = UIImpactFeedbackGenerator(style: .soft)
    private let rigidImpact = UIImpactFeedbackGenerator(style: .rigid)
    private let lightImpact = UIImpactFeedbackGenerator(style: .light)
    private let notification = UINotificationFeedbackGenerator()
    private let selectionGenerator = UISelectionFeedbackGenerator()

    private let supportsCoreHaptics: Bool

    private init() {
        self.supportsCoreHaptics = CHHapticEngine.capabilitiesForHardware().supportsHaptics
    }

    // MARK: - Holding SOS (continuous 0.2 -> 1.0 ramp)

    /// Begins the continuous Core Haptics hold ramp. Safe to call on simulator.
    func startSOSRamp() {
        stopSOSRamp()
        heavyImpact.prepare()
        notification.prepare()

        guard supportsCoreHaptics else { return }

        do {
            let hapticEngine = try ensureEngine()
            let intensity = CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.2)
            let sharpness = CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.25)
            // Duration exceeds the 1.5 s hold slightly so it never drops out before completion.
            let event = CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [intensity, sharpness],
                relativeTime: 0,
                duration: Motion.sosRampMaxDuration
            )
            let pattern = try CHHapticPattern(events: [event], parameters: [])
            let player = try hapticEngine.makeAdvancedPlayer(with: pattern)
            try player.start(atTime: CHHapticTimeImmediate)
            rampPlayer = player
            isRamping = true
        } catch {
            rampPlayer = nil
            isRamping = false
        }
    }

    /// Updates continuous SOS hold intensity smoothly from 0.2 to 1.0 as progress moves 0...1.
    func updateSOSRamp(progress: Double) {
        guard isRamping, let player = rampPlayer else { return }
        let clamped = Float(min(max(progress, 0), 1))
        let intensityValue = 0.2 + clamped * 0.8
        let sharpnessValue = 0.25 + clamped * 0.65

        let intensity = CHHapticDynamicParameter(
            parameterID: .hapticIntensityControl,
            value: intensityValue,
            relativeTime: 0
        )
        let sharpness = CHHapticDynamicParameter(
            parameterID: .hapticSharpnessControl,
            value: sharpnessValue,
            relativeTime: 0
        )

        try? player.sendParameters([intensity, sharpness], atTime: CHHapticTimeImmediate)
    }

    /// Stops the continuous SOS ramp cleanly on early release or completion.
    func stopSOSRamp() {
        guard isRamping || rampPlayer != nil else { return }
        try? rampPlayer?.stop(atTime: CHHapticTimeImmediate)
        rampPlayer = nil
        isRamping = false
    }

    // MARK: - Discrete Moments (DESIGN.md §5)

    /// SOS triggered: heavy impact, then warning notification.
    func sosTriggered() {
        stopSOSRamp()
        heavyImpact.prepare()
        notification.prepare()
        heavyImpact.impactOccurred(intensity: 1.0)
        Task { @MainActor [notification] in
            try? await Task.sleep(for: Motion.sosHapticFollowUpDelay)
            notification.notificationOccurred(.warning)
        }
    }

    /// Countdown tick: soft normally, rigid during the final 10 seconds.
    func countdownTick(isFinalTen: Bool) {
        if isFinalTen {
            rigidImpact.prepare()
            rigidImpact.impactOccurred(intensity: 0.9)
        } else {
            softImpact.prepare()
            softImpact.impactOccurred(intensity: 0.65)
        }
    }

    /// Cancelled / "I'm OK": success notification.
    func cancelled() {
        notification.prepare()
        notification.notificationOccurred(.success)
    }

    /// Contact reached: light impact.
    func contactReached() {
        lightImpact.prepare()
        lightImpact.impactOccurred(intensity: 0.8)
    }

    /// Any error: error notification.
    func error() {
        notification.prepare()
        notification.notificationOccurred(.error)
    }

    /// Subtle confirmation for meaningful state switches (e.g. selecting a tag or Eclipse state).
    func selection() {
        selectionGenerator.prepare()
        selectionGenerator.selectionChanged()
    }

    // MARK: - Core Haptics Engine Lifecycle

    private func ensureEngine() throws -> CHHapticEngine {
        if let engine {
            try engine.start()
            return engine
        }
        let newEngine = try CHHapticEngine()
        newEngine.isAutoShutdownEnabled = true
        newEngine.stoppedHandler = { [weak self] _ in
            Task { @MainActor in
                self?.rampPlayer = nil
                self?.isRamping = false
            }
        }
        newEngine.resetHandler = { [weak self] in
            Task { @MainActor in
                self?.rampPlayer = nil
                self?.isRamping = false
                try? self?.engine?.start()
            }
        }
        try newEngine.start()
        engine = newEngine
        return newEngine
    }
}
