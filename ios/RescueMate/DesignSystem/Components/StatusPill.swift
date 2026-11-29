import SwiftUI

/// Semantic visual tones for `StatusPill`. Always paired with an SF Symbol and text label.
enum StatusTone: Sendable {
    case signal
    case amber
    case pink
    case ice
    case neutral

    var foreground: Color {
        switch self {
        case .signal: Color.rm.signal
        case .amber: Color.rm.amber
        case .pink: Color.rm.pink
        case .ice: Color.rm.ice
        case .neutral: Color.rm.textSecondary
        }
    }

    var softBackground: Color {
        switch self {
        case .signal: Color.rm.signalSoft
        case .amber: Color.rm.amberSoft
        case .pink: Color.rm.pinkSoft
        case .ice: Color.rm.iceSoft
        case .neutral: Color.rm.neutralSoft
        }
    }

    var defaultSymbol: String {
        switch self {
        case .signal: "checkmark.shield.fill"
        case .amber: "exclamationmark.triangle.fill"
        case .pink: "exclamationmark.circle.fill"
        case .ice: "waveform"
        case .neutral: "pause.circle.fill"
        }
    }
}

/// Compact status pill: a dot (live) or an SF Symbol (still) + a monospaced telemetry word (DESIGN.md §2, §6).
/// The indicator dot pulses solely for live states and freezes cleanly under Reduce Motion.
struct StatusPill: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    let label: String
    let tone: StatusTone
    let systemImage: String
    let isLive: Bool

    @State private var isPulsing = false

    init(
        _ label: String,
        tone: StatusTone,
        systemImage: String? = nil,
        isLive: Bool = false
    ) {
        self.label = label
        self.tone = tone
        self.systemImage = systemImage ?? tone.defaultSymbol
        self.isLive = isLive
    }

    // Convenience presets matching DESIGN.md §6 and §7.
    static var protected: StatusPill {
        StatusPill("Protected", tone: .signal, systemImage: "checkmark.shield.fill", isLive: true)
    }

    /// Protection is on but something it depends on is missing (location, notifications, a contact).
    static var needsAttention: StatusPill {
        StatusPill("Needs attention", tone: .amber, systemImage: "exclamationmark.triangle.fill", isLive: false)
    }

    static var paused: StatusPill {
        StatusPill("Paused", tone: .neutral, systemImage: "pause.circle.fill", isLive: false)
    }

    static var offline: StatusPill {
        StatusPill("Offline", tone: .amber, systemImage: "wifi.slash", isLive: false)
    }

    static var online: StatusPill {
        StatusPill("Online", tone: .signal, systemImage: "dot.radiowaves.left.and.right", isLive: true)
    }

    static var onDevice: StatusPill {
        StatusPill("On device", tone: .ice, systemImage: "cpu", isLive: true)
    }

    static var alerting: StatusPill {
        StatusPill("Alerting", tone: .pink, systemImage: "bell.and.waves.left.and.right.fill", isLive: true)
    }

    private var borderColor: Color {
        if contrast == .increased {
            return tone.foreground
        }
        return tone == .neutral ? Color.rm.line : tone.foreground.opacity(Metrics.wordmarkInnerGlowOpacity)
    }

    var body: some View {
        let shape = Capsule(style: .continuous)
        HStack(spacing: Spacing.s) {
            // One mark, not two: a breathing dot for a live state, a symbol for a still one.
            if isLive {
                liveDot
            } else {
                Image(systemName: systemImage)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(tone.foreground)
                    .accessibilityHidden(true)
            }
            Text(label)
                .textStyle(.telemetry)
                .foregroundStyle(tone == .neutral ? Color.rm.textSecondary : Color.rm.textPrimary)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s)
        .background {
            if reduceTransparency {
                shape.fill(Color.rm.ink)
            } else {
                ZStack {
                    shape.fill(.thinMaterial)
                    shape.fill(Color.rm.inkSurface)
                    shape.fill(tone.softBackground)
                }
            }
        }
        .overlay {
            shape.strokeBorder(
                borderColor,
                lineWidth: contrast == .increased ? Stroke.focus : Stroke.hairline
            )
        }
        .clipShape(shape)
        // A badge beside a title cannot keep growing: past AX1 a single word breaks mid-word. The system's
        // large content viewer shows it at full size on a long press instead.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .accessibilityShowsLargeContentViewer {
            Label(label, systemImage: systemImage)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Status: \(label)")
        .onAppear {
            startPulseIfNeeded()
        }
        .onChange(of: isLive) { _, _ in
            startPulseIfNeeded()
        }
        .onChange(of: reduceMotion) { _, _ in
            startPulseIfNeeded()
        }
    }

    private var liveDot: some View {
        ZStack {
            if isLive && !reduceMotion {
                Circle()
                    .stroke(tone.foreground, lineWidth: Stroke.hairline)
                    .frame(width: Metrics.statusDotSize, height: Metrics.statusDotSize)
                    .scaleEffect(isPulsing ? Metrics.statusDotPulseScale : 1.0)
                    .opacity(isPulsing ? 0.0 : 0.75)
            }
            Circle()
                .fill(tone.foreground)
                .frame(width: Metrics.statusDotSize, height: Metrics.statusDotSize)
        }
        .frame(width: Metrics.statusDotSize, height: Metrics.statusDotSize)
        .accessibilityHidden(true)
    }

    private func startPulseIfNeeded() {
        guard isLive, !reduceMotion else {
            isPulsing = false
            return
        }
        isPulsing = false
        withAnimation(.easeOut(duration: Motion.statusPulseDuration).repeatForever(autoreverses: false)) {
            isPulsing = true
        }
    }
}

#Preview("StatusPill") {
    VStack(spacing: Spacing.m) {
        StatusPill.protected
        StatusPill.paused
        StatusPill.offline
        StatusPill.online
        StatusPill.onDevice
        StatusPill.alerting
    }
    .padding(Spacing.xl)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.rm.void)
    .preferredColorScheme(.dark)
}
