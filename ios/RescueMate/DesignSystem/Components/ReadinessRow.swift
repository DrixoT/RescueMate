import SwiftUI

/// Single attention item on Guard or Setup with the direct action that resolves it (DESIGN.md §6).
/// Uses `amber` paired with an SF Symbol and plain action label, reflowing cleanly through AX5.
struct ReadinessRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    let title: String
    let detail: String
    let actionLabel: String
    var systemImage: String = "exclamationmark.triangle.fill"
    var isLoading: Bool = false
    var isDisabled: Bool = false
    let action: () -> Void

    var body: some View {
        Button {
            guard !isLoading else { return }
            action()
        } label: {
            GlassCard(
                padding: Spacing.l,
                borderColor: contrast == .increased
                    ? Color.rm.amber
                    : Color.rm.amber.opacity(Metrics.wordmarkInnerGlowOpacity)
            ) {
                rowContent
            }
        }
        .buttonStyle(ReadinessRowButtonStyle())
        .disabled(isDisabled || isLoading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title). \(detail)")
        .accessibilityValue(isLoading ? "Loading" : "")
        .accessibilityHint("Double-tap to \(actionLabel.lowercased())")
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder
    private var rowContent: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: Spacing.m) {
                HStack(alignment: .top, spacing: Spacing.m) {
                    statusIcon
                    textBlock
                }
                trailingAction
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(spacing: Spacing.m) {
                statusIcon
                textBlock
                Spacer(minLength: Spacing.s)
                trailingAction
            }
        }
    }

    private var statusIcon: some View {
        ZStack {
            Circle()
                .fill(Color.rm.amberSoft)
            Image(systemName: systemImage)
                .font(.callout.weight(.semibold))
                .foregroundStyle(Color.rm.amber)
        }
        .frame(width: Metrics.avatarSize, height: Metrics.avatarSize)
        .accessibilityHidden(true)
    }

    private var textBlock: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text(title)
                .textStyle(.headline)
                .foregroundStyle(Color.rm.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Text(detail)
                .textStyle(.footnote)
                .foregroundStyle(Color.rm.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var trailingAction: some View {
        if isLoading {
            ProgressView()
                .tint(Color.rm.amber)
        } else {
            HStack(spacing: Spacing.xs) {
                Text(actionLabel)
                    .textStyle(.telemetry)
                    .foregroundStyle(Color.rm.amber)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Color.rm.amber)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, Spacing.m)
            .padding(.vertical, Spacing.s)
            .background(Capsule(style: .continuous).fill(Color.rm.amberSoft))
        }
    }
}

private struct ReadinessRowButtonStyle: ButtonStyle {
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

#Preview("ReadinessRow") {
    VStack(spacing: Spacing.m) {
        ReadinessRow(
            title: "Location access is off",
            detail: "Allow Always access so your circle receives your position.",
            actionLabel: "Allow",
            systemImage: "location.slash.fill",
            action: {}
        )
        ReadinessRow(
            title: "Heart-rate sensor disconnected",
            detail: "Reconnect your wearable to monitor for unusual rates.",
            actionLabel: "Connect",
            systemImage: "heart.slash",
            isLoading: true,
            action: {}
        )
        ReadinessRow(
            title: "No emergency contacts yet",
            detail: "Add at least one trusted person before turning Guard on.",
            actionLabel: "Add",
            isDisabled: true,
            action: {}
        )
    }
    .padding(Spacing.gutter)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.rm.void)
    .preferredColorScheme(.dark)
}
