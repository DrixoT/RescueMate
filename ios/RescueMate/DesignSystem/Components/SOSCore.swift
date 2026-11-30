import SwiftUI

/// Finger-driven 1.5 s hold target centred over the Home Eclipse orb (DESIGN.md §1, §5, §6, §9).
/// Reports live hold progress (0...1) so the Eclipse lights its rim ticks under the finger without lag,
/// and ramps Core Haptics with it. The ticks, and their spring back on an early release, are the Eclipse's;
/// this control draws only the word and the prompt.
struct SOSCore: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    let diameter: CGFloat
    let isLoading: Bool
    let isDisabled: Bool
    /// False while another screen covers this one. Unlike `isDisabled` it does not dim the control;
    /// it ends a hold in progress and refuses to complete one.
    let isActive: Bool
    let prompt: String
    let progressBinding: Binding<Double>?
    let onProgressChange: ((Double) -> Void)?
    let onTrigger: () -> Void

    @State private var visualProgress: Double = 0
    @State private var isHolding = false
    @State private var holdTask: Task<Void, Never>?
    @State private var hasTriggeredInGesture = false
    /// True only while a finger is down. SwiftUI resets it when the touch ends *or is cancelled by the
    /// system* (a call, a banner, Control Center), which `onEnded` alone never reports.
    @GestureState private var isPressed = false

    init(
        diameter: CGFloat = Metrics.sosDefaultDiameter,
        isLoading: Bool = false,
        isDisabled: Bool = false,
        isActive: Bool = true,
        prompt: String = "Hold to alert your circle",
        progress: Binding<Double>? = nil,
        onProgressChange: ((Double) -> Void)? = nil,
        onTrigger: @escaping () -> Void
    ) {
        self.diameter = max(diameter, Metrics.sosMinDiameter)
        self.isLoading = isLoading
        self.isDisabled = isDisabled
        self.isActive = isActive
        self.prompt = prompt
        self.progressBinding = progress
        self.onProgressChange = onProgressChange
        self.onTrigger = onTrigger
    }

    private var isInteractive: Bool {
        !isDisabled && !isLoading && isActive
    }

    /// A finger still down, the app in front, and the control still live and uncovered.
    private var mayComplete: Bool {
        isPressed && scenePhase == .active && isInteractive
    }

    private var activePrompt: String {
        if isLoading { return "Starting alert" }
        if isHolding { return "Keep holding" }
        return prompt
    }

    private var promptColor: Color {
        if isHolding { return Color.rm.ember }
        if isDisabled { return Color.rm.textTertiary }
        return Color.rm.textSecondary
    }

    var body: some View {
        centerContent
            .frame(width: diameter, height: diameter)
        .scaleEffect(isHolding && !reduceMotion ? Motion.pressScale : 1.0)
        .animation(Motion.resolved(Motion.press, reduceMotion: reduceMotion), value: isHolding)
        .contentShape(Circle())
        .highPriorityGesture(holdGesture)
        .opacity(isDisabled ? Metrics.disabledOpacity : 1.0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("SOS. Double-tap and hold to alert your circle")
        .accessibilityValue(accessibilityValueText)
        .accessibilityHint("Hold for 1.5 seconds, or activate the Start SOS countdown action")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Start SOS countdown") {
            guard isInteractive else { return }
            triggerImmediately()
        }
        .onChange(of: isPressed) { _, pressed in
            // The finger left the glass, by choice or because the system took the touch away.
            if !pressed {
                if isHolding { cancelHold(animateReset: true) }
                hasTriggeredInGesture = false
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active, isHolding { cancelHold(animateReset: false) }
        }
        .onChange(of: isInteractive) { _, interactive in
            // Disabled or covered by another screen mid-hold: the hold ends, it does not finish unseen.
            if !interactive, isHolding { cancelHold(animateReset: false) }
        }
        // Full Keyboard Access: focusable, and Return or Space starts the countdown, which is itself
        // the confirmation step.
        .focusable(isInteractive)
        .onKeyPress(keys: [.return, .space]) { _ in
            guard isInteractive else { return .ignored }
            triggerImmediately()
            return .handled
        }
        .onDisappear {
            cancelHold(animateReset: false)
        }
    }

    private var centerContent: some View {
        VStack(spacing: Spacing.m) {
            if isLoading {
                ProgressView()
                    .tint(Color.rm.textPrimary)
                    .controlSize(.large)
            } else {
                // The word, not a status badge: this is the help button, and it works whether or not
                // automatic protection is paused.
                Text("SOS")
                    .textStyle(.heroNumber)
                    .foregroundStyle(glyphColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }

            Text(activePrompt)
                .textStyle(.footnote)
                .foregroundStyle(promptColor)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
                .animation(Motion.resolved(Motion.press, reduceMotion: reduceMotion), value: activePrompt)
        }
        // The word and the prompt stop growing at xxxLarge and stay inside the square inscribed in the disc,
        // so at accessibility sizes no text reaches the bright rim. The control's VoiceOver label carries them.
        .frame(maxWidth: diameter * Metrics.sosInscribedRatio)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityHidden(true)
    }

    private var glyphColor: Color {
        if isHolding { return Color.rm.ember }
        if isDisabled { return Color.rm.textTertiary }
        return Color.rm.textPrimary
    }

    private var accessibilityValueText: String {
        if isLoading { return "Starting countdown" }
        if isDisabled { return "Disabled" }
        if isHolding { return "\(Int((visualProgress * 100).rounded())) percent" }
        return "Ready"
    }

    private var holdGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($isPressed) { _, pressed, _ in pressed = true }
            .onChanged { value in
                guard isInteractive else { return }
                let center = CGPoint(x: diameter / 2, y: diameter / 2)
                let dx = value.location.x - center.x
                let dy = value.location.y - center.y
                let maxRadius = (diameter / 2) + Metrics.sosHysteresisPadding

                if hypot(dx, dy) > maxRadius {
                    if isHolding {
                        cancelHold(animateReset: true)
                    }
                    return
                }

                if !isHolding && !hasTriggeredInGesture {
                    beginHold()
                }
            }
            .onEnded { _ in
                if isHolding {
                    cancelHold(animateReset: true)
                }
                hasTriggeredInGesture = false
            }
    }

    private func beginHold() {
        holdTask?.cancel()
        isHolding = true
        hasTriggeredInGesture = false
        Haptics.shared.startSOSRamp()

        let startTime = Date()
        holdTask = Task { @MainActor in
            while !Task.isCancelled {
                let elapsed = Date().timeIntervalSince(startTime)
                let progress = min(max(elapsed / Motion.sosHoldDuration, 0), 1)
                visualProgress = progress
                reportProgress(progress)
                Haptics.shared.updateSOSRamp(progress: progress)

                if progress >= 1.0 {
                    // Only a finger that is still down, in the foreground, may start an emergency.
                    if mayComplete {
                        completeHold()
                    } else {
                        cancelHold(animateReset: true)
                    }
                    return
                }

                try? await Task.sleep(for: .seconds(Motion.sosTickInterval))
            }
        }
    }

    private func completeHold() {
        holdTask?.cancel()
        holdTask = nil
        isHolding = false
        hasTriggeredInGesture = true
        Haptics.shared.sosTriggered()
        onTrigger()

        // Reset the local ring without dropping Eclipse charging back to 0 so the orb morphs
        // continuously into the countdown without a flash.
        withAnimation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion)) {
            visualProgress = 0
        }
    }

    private func cancelHold(animateReset: Bool) {
        holdTask?.cancel()
        holdTask = nil
        isHolding = false
        Haptics.shared.stopSOSRamp()

        if animateReset {
            withAnimation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion)) {
                visualProgress = 0
            }
        } else {
            visualProgress = 0
        }
        reportProgress(0)
    }

    private func triggerImmediately() {
        Haptics.shared.sosTriggered()
        onTrigger()
    }

    private func reportProgress(_ value: Double) {
        progressBinding?.wrappedValue = value
        onProgressChange?(value)
    }
}

#Preview("SOSCore") {
    struct PreviewHost: View {
        @State private var eclipse = EclipseController()
        @State private var triggered = false

        var body: some View {
            ZStack {
                EclipseBackground()
                VStack(spacing: Spacing.section) {
                    SOSCore(
                        onProgressChange: { progress in
                            eclipse.state = progress > 0
                                ? .charging(progress: progress)
                                : .guarding(heartRate: 72)
                        },
                        onTrigger: {
                            triggered = true
                            eclipse.state = .countdown(start: .now, deadline: .now.addingTimeInterval(10))
                        }
                    )
                    if triggered {
                        QuietButton("Reset") {
                            triggered = false
                            eclipse.state = .guarding(heartRate: 72)
                        }
                    }
                }
            }
            .environment(eclipse)
            .onAppear { eclipse.state = .guarding(heartRate: 72) }
            .preferredColorScheme(.dark)
        }
    }
    return PreviewHost()
}
