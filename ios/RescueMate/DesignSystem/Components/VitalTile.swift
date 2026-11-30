import SwiftUI

/// Compact vital readout tile in glass: telemetry label, hero SF Pro value, and optional live `HeartTrace`.
/// Displays an explicit empty state (`—` and a plain status note) when no live value exists.
struct VitalTile: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let label: String
    let systemImage: String
    let value: String?
    let unit: String?
    let caption: String?
    let emptyCaption: String
    /// A standing fact about this reading, pinned to the tile's foot (location: when it is shared).
    let note: String?
    let traceSamples: [Double]?
    let accentColor: Color
    let valueStyle: RMTextStyle
    let fillHeight: Bool
    /// A shorter tile for when Guard also shows a banner: the reading in `sectionTitle`, a shorter trace and
    /// no note, so the banner, both tiles and the circle fit above the tab bar.
    let isCompact: Bool
    let isLoading: Bool
    let isDisabled: Bool
    let action: (() -> Void)?

    init(
        label: String,
        systemImage: String,
        value: String?,
        unit: String? = nil,
        caption: String? = nil,
        emptyCaption: String = "No sensor",
        note: String? = nil,
        traceSamples: [Double]? = nil,
        accentColor: Color = Color.rm.textSecondary,
        valueStyle: RMTextStyle = .heroNumber,
        fillHeight: Bool = false,
        isCompact: Bool = false,
        isLoading: Bool = false,
        isDisabled: Bool = false,
        action: (() -> Void)? = nil
    ) {
        self.label = label
        self.systemImage = systemImage
        self.value = value
        self.unit = unit
        self.caption = caption
        self.emptyCaption = emptyCaption
        self.note = note
        self.traceSamples = traceSamples
        self.accentColor = accentColor
        self.valueStyle = valueStyle
        self.fillHeight = fillHeight
        self.isCompact = isCompact
        self.isLoading = isLoading
        self.isDisabled = isDisabled
        self.action = action
    }

    private var hasValue: Bool {
        if let value {
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return false
    }

    var body: some View {
        Group {
            if let action {
                Button(action: action) {
                    tileContent
                }
                .buttonStyle(VitalTileButtonStyle())
                .disabled(isDisabled || isLoading)
            } else {
                tileContent
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary)
        .accessibilityAddTraits(action == nil ? [] : .isButton)
    }

    private var tileContent: some View {
        GlassCard(interactive: action != nil) {
            VStack(alignment: .leading, spacing: Spacing.m) {
                HStack(spacing: Spacing.xs) {
                    Image(systemName: systemImage)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(hasValue ? accentColor : Color.rm.textTertiary)
                        .accessibilityHidden(true)
                    TelemetryLabel(label, color: Color.rm.textTertiary)
                    Spacer(minLength: 0)
                    if isLoading {
                        ProgressView()
                            .tint(Color.rm.textSecondary)
                            .controlSize(.small)
                    } else if action != nil {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.rm.textTertiary)
                            .accessibilityHidden(true)
                    }
                }

                HStack(alignment: .firstTextBaseline, spacing: Spacing.xs) {
                    if valueStyle == .heroNumber {
                        Text(hasValue ? (value ?? "—") : "—")
                            .textStyle(isCompact ? .sectionTitle : .heroNumber)
                            .foregroundStyle(hasValue ? Color.rm.textPrimary : Color.rm.textTertiary)
                            .contentTransition(.numericText())
                            .lineLimit(1)
                            .minimumScaleFactor(0.55)
                    } else {
                        Text(hasValue ? (value ?? "—") : "—")
                            .textStyle(hasValue || isCompact ? valueStyle : .heroNumber)
                            .foregroundStyle(hasValue ? Color.rm.textPrimary : Color.rm.textTertiary)
                            .lineLimit(2)
                            .minimumScaleFactor(0.8)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if hasValue, let unit {
                        Text(unit)
                            .textStyle(.telemetry)
                            .foregroundStyle(Color.rm.textTertiary)
                            .lineLimit(1)
                    }
                }
                .animation(
                    Motion.resolved(Motion.press, reduceMotion: reduceMotion),
                    value: value
                )
                // Disabled dims only the reading and its trace; the label and caption stay readable.
                .opacity(isDisabled ? Metrics.disabledOpacity : 1.0)

                if let traceSamples, hasValue {
                    if isDisabled, let caption {
                        // A disabled trace is a still line; its caption takes its place, so the tile keeps
                        // its live height and says why it is still.
                        footer(caption, color: Color.rm.textSecondary)
                            .frame(maxWidth: .infinity, minHeight: Metrics.heartTraceHeight, alignment: .bottomLeading)
                    } else {
                        // The trace is the pulse itself, drawn in the Eclipse heartbeat's pink.
                        HeartTrace(
                            samples: traceSamples,
                            tint: Color.rm.pinkHot,
                            height: isCompact ? Metrics.heartTraceCompactHeight : Metrics.heartTraceHeight
                        )
                            .opacity(isDisabled ? Metrics.disabledOpacity : 1.0)
                    }
                }

                if fillHeight && (traceSamples == nil || !hasValue) && valueStyle == .heroNumber && !isCompact {
                    Spacer(minLength: 0)
                }

                if let footerText = hasValue ? caption : emptyCaption, !captionReplacesTrace {
                    footer(footerText, color: hasValue ? Color.rm.textSecondary : Color.rm.textTertiary)
                }

                if let note, !isCompact {
                    if fillHeight { Spacer(minLength: 0) }
                    Text(note)
                        .textStyle(.footnote)
                        .foregroundStyle(Color.rm.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxHeight: fillHeight ? .infinity : nil, alignment: .topLeading)
        }
    }

    private var captionReplacesTrace: Bool {
        isDisabled && caption != nil && traceSamples != nil && hasValue
    }

    private func footer(_ text: String, color: Color) -> some View {
        Text(text)
            .textStyle(.footnote)
            .foregroundStyle(color)
            .contentTransition(.numericText())
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var accessibilitySummary: String {
        if isLoading {
            return "\(label), loading"
        }
        if hasValue, let value {
            let unitPart = unit.map { " \($0)" } ?? ""
            let captionPart = caption.map { ", \($0)" } ?? ""
            let notePart = note.map { ". \($0)" } ?? ""
            return "\(label), \(value)\(unitPart)\(captionPart)\(notePart)"
        }
        return "\(label), \(emptyCaption)"
    }
}

private struct VitalTileButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let isPressed = configuration.isPressed && isEnabled
        configuration.label
            .scaleEffect(isPressed && !reduceMotion ? Motion.pressScale : 1.0)
            .opacity(isEnabled ? (isPressed ? Metrics.pressedOpacity : 1.0) : Metrics.disabledOpacity)
            .animation(Motion.resolved(Motion.press, reduceMotion: reduceMotion), value: isPressed)
    }
}

#Preview("VitalTile") {
    VStack(spacing: Spacing.l) {
        HStack(spacing: Spacing.m) {
            VitalTile(
                label: "Heart rate",
                systemImage: "heart.fill",
                value: "72",
                unit: "bpm",
                caption: "Resting",
                traceSamples: [69, 71, 70, 73, 72, 71, 72, 74, 72]
            )
            VitalTile(
                label: "Location",
                systemImage: "location.fill",
                value: "8",
                unit: "m",
                caption: "High accuracy"
            )
        }
        VitalTile(
            label: "Heart rate",
            systemImage: "heart.slash",
            value: nil,
            emptyCaption: "No sensor"
        )
    }
    .padding(Spacing.gutter)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.rm.void)
    .preferredColorScheme(.dark)
}
