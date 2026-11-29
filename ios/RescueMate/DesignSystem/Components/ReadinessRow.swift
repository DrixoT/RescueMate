import SwiftUI

/// Single attention item on Guard or Setup with the direct action that resolves it (DESIGN.md §6).
/// Uses `amber` paired with an SF Symbol; the action is a sentence-case line under the text.
struct ReadinessRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    let title: String
    let detail: String
    let actionLabel: String?
    var systemImage: String = "exclamationmark.triangle.fill"
    var isLoading: Bool = false
    var isDisabled: Bool = false
    let action: (() -> Void)?

    init(
        title: String,
        detail: String,
        actionLabel: String,
        systemImage: String = "exclamationmark.triangle.fill",
        isLoading: Bool = false,
        isDisabled: Bool = false,
        action: @escaping () -> Void
    ) {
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
                .accessibilityValue(isLoading ? "Loading" : "")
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
            borderColor: contrast == .increased
                ? Color.rm.amber
                : Color.rm.amber.opacity(Metrics.wordmarkInnerGlowOpacity)
        ) {
            rowContent
        }
    }

    /// One layout at every text size: the action sits under the words it belongs to, so the title keeps
    /// the full width and stays on one line.
    private var rowContent: some View {
        HStack(alignment: .top, spacing: Spacing.m) {
            statusIcon
            VStack(alignment: .leading, spacing: Spacing.s) {
                textBlock
                if action != nil {
                    inlineAction
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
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
