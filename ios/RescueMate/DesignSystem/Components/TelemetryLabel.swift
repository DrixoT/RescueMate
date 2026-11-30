import SwiftUI

/// Monospaced uppercase telemetry eyebrow or status label (DESIGN.md §3, §6).
/// At most three words, never a sentence; optional `// ` prefix (one per screen at most).
struct TelemetryLabel: View {
    let text: String
    let prefixed: Bool
    let large: Bool
    let color: Color
    let systemImage: String?

    init(
        _ text: String,
        prefixed: Bool = false,
        large: Bool = false,
        color: Color = Color.rm.textTertiary,
        systemImage: String? = nil
    ) {
        self.text = text
        self.prefixed = prefixed
        self.large = large
        self.color = color
        self.systemImage = systemImage
    }

    private var displayText: String {
        text // The website's "// " eyebrow is not used in the app: it reads as noise to a person in distress.
    }

    var body: some View {
        HStack(spacing: Spacing.xs) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
            Text(displayText)
                .textStyle(large ? .telemetryLarge : .telemetry)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(color)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

#Preview("TelemetryLabel") {
    VStack(alignment: .leading, spacing: Spacing.m) {
        TelemetryLabel("Live location", prefixed: true, color: Color.rm.signal)
        TelemetryLabel("Sensor 72 bpm")
        TelemetryLabel("Emergency circle", large: true, color: Color.rm.textSecondary)
        TelemetryLabel("Assistant speaking", color: Color.rm.textSecondary, systemImage: "waveform")
    }
    .padding(Spacing.xl)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .background(Color.rm.void)
    .preferredColorScheme(.dark)
}
