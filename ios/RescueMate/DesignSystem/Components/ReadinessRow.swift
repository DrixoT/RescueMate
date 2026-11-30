import SwiftUI

/// Single attention item on Guard or Setup with the direct action that resolves it (DESIGN.md §6).
/// Amber glass edge and an SF Symbol. The action is an amber capsule beside the words; at accessibility
/// sizes it moves under them so the title keeps the full width. On Guard it is the one needs-attention
/// banner, and `counter` ("1 of 3") says more are open.
struct ReadinessRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let title: String
    let detail: String
    let actionLabel: String?
    var systemImage: String = "exclamationmark.triangle.fill"
    var isLoading: Bool = false
    var isDisabled: Bool = false
    var counter: String?
    let action: (() -> Void)?

    init(
        title: String,
        detail: String,
        actionLabel: String,
        systemImage: String = "exclamationmark.triangle.fill",
        isLoading: Bool = false,
        isDisabled: Bool = false,
        counter: String? = nil,
        action: @escaping () -> Void
    ) {
        self.counter = counter
        self.title = title
        self.detail = detail
        self.actionLabel = actionLabel
        self.systemImage = systemImage
        self.isLoading = isLoading
        self.isDisabled = isDisabled
        self.action = action
    }

    init(
        title: String,
        detail: String,
        systemImage: String = "exclamationmark.triangle.fill",
        isDisabled: Bool = false
    ) {
        self.title = title
        self.detail = detail
        self.actionLabel = nil
        self.systemImage = systemImage
        self.isLoading = false
        self.isDisabled = isDisabled
        self.action = nil
    }

    var body: some View {
        Group {
            if let action, let actionLabel {
                Button {
                    guard !isLoading else { return }
                    action()
                } label: {
                    card
                }
                .buttonStyle(ReadinessRowButtonStyle())
                .disabled(isDisabled || isLoading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(title). \(detail)")
                .accessibilityValue(isLoading ? "Loading" : (counter ?? ""))
                .accessibilityHint("Double-tap to \(actionLabel.lowercased())")
                .accessibilityAddTraits(.isButton)
            } else {
                card
                    .opacity(isDisabled ? Metrics.disabledOpacity : 1.0)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(title). \(detail)")
            }
        }
    }

    private var card: some View {
        GlassCard(
            padding: Spacing.l,
            edgeTint: Color.rm.amber
        ) {
            rowContent
        }
    }

    /// Beside the words at reading sizes; under them at accessibility sizes, where the title needs the width.
    @ViewBuilder
    private var rowContent: some View {
        if action != nil, !dynamicTypeSize.isAccessibilitySize {
            HStack(alignment: .center, spacing: Spacing.m) {
                statusIcon
                textBlock(showsCounter: false)
                    .frame(maxWidth: .infinity, alignment: .leading)
                // The count rides under the fix, so it never costs the words a line.
                VStack(alignment: .trailing, spacing: Spacing.xs) {
                    actionCapsule
                    counterText
                }
                .fixedSize()
            }
        } else {
            HStack(alignment: .top, spacing: Spacing.m) {
                statusIcon
                VStack(alignment: .leading, spacing: Spacing.s) {
                    textBlock(showsCounter: true)
                    if action != nil {
                        inlineAction
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// The fix, as one amber capsule: dark label on amber (well above 4.5:1).
    @ViewBuilder
    private var actionCapsule: some View {
        if isLoading {
            ProgressView()
                .tint(Color.rm.amber)
                .frame(minWidth: Metrics.minHitTarget, minHeight: Metrics.minHitTarget)
        } else if let actionLabel {
            Text(actionLabel)
                .textStyle(.headline)
                .foregroundStyle(Color.rm.void)
                .lineLimit(1)
                .padding(.horizontal, Spacing.l)
                .frame(minHeight: Metrics.minHitTarget - Spacing.s)
                .background(Capsule(style: .continuous).fill(Color.rm.amber))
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

    private func textBlock(showsCounter: Bool) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text(title)
                .textStyle(.headline)
                .foregroundStyle(Color.rm.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Text(detail)
                .textStyle(.footnote)
                .foregroundStyle(Color.rm.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if showsCounter {
                counterText
                    .padding(.top, Spacing.xs)
            }
        }
    }

    @ViewBuilder
    private var counterText: some View {
        if let counter {
            Text(counter)
                .textStyle(.telemetry)
                .foregroundStyle(Color.rm.amber)
        }
    }

    @ViewBuilder
    private var inlineAction: some View {
        if isLoading {
            ProgressView()
                .tint(Color.rm.amber)
        } else if let actionLabel {
            // Sentence case at reading size: it says what the person gets, not where to go.
            HStack(spacing: Spacing.xs) {
                Text(actionLabel)
                    .textStyle(.headline)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(Color.rm.amber)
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
