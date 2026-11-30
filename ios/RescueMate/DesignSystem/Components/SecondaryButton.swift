import SwiftUI

// MARK: - SecondaryButtonStyle (DESIGN.md §4, §6)

/// Full-width 56 pt glass capsule, the secondary action. The press is one scale on `Motion.press`; the
/// glass is not interactive, because its own press response would scale the button a second time.
struct SecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var isLoading: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        let isPressed = configuration.isPressed && isEnabled && !isLoading

        ZStack {
            configuration.label
                .textStyle(.headline)
                .foregroundStyle(Color.rm.textPrimary)
                .multilineTextAlignment(.center)
                .opacity(isLoading ? 0 : 1)

            if isLoading {
                ProgressView()
                    .tint(Color.rm.textPrimary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.vertical, Spacing.l)
        .frame(maxWidth: .infinity, minHeight: Metrics.buttonHeight)
        .glassCapsule()
        .scaleEffect(isPressed && !reduceMotion ? Motion.pressScale : 1.0)
        // The dim still says "pressed" when Reduce Motion takes the scale away.
        .opacity(isEnabled ? (isPressed ? Metrics.pressedOpacity : 1.0) : Metrics.disabledOpacity)
        .animation(Motion.resolved(Motion.press, reduceMotion: reduceMotion), value: isPressed)
        .animation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion), value: isLoading)
        .contentShape(Capsule(style: .continuous))
    }
}

extension ButtonStyle where Self == SecondaryButtonStyle {
    static var rmSecondary: SecondaryButtonStyle { SecondaryButtonStyle() }

    static func rmSecondary(isLoading: Bool) -> SecondaryButtonStyle {
        SecondaryButtonStyle(isLoading: isLoading)
    }
}

// MARK: - SecondaryButton Convenience View

struct SecondaryButton: View {
    let title: String
    var systemImage: String? = nil
    /// A brand mark drawn in its own colours (Google's "G"), in place of a symbol.
    var mark: Image? = nil
    var isLoading: Bool = false
    var isDisabled: Bool = false
    let action: () -> Void

    init(
        _ title: String,
        systemImage: String? = nil,
        mark: Image? = nil,
        isLoading: Bool = false,
        isDisabled: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.mark = mark
        self.isLoading = isLoading
        self.isDisabled = isDisabled
        self.action = action
    }

    var body: some View {
        Button {
            guard !isLoading else { return }
            action()
        } label: {
            HStack(spacing: Spacing.s) {
                if let mark {
                    // The mark is set in the text itself, so when large type wraps the words it stays with them as
                    // one centred unit instead of hanging beside the block.
                    let markText = Text(mark.renderingMode(.original)).baselineOffset(Metrics.inlineMarkBaselineOffset)
                    Text("\(markText)  \(title)")
                        .multilineTextAlignment(.center)
                } else {
                    if let systemImage {
                        Image(systemName: systemImage)
                            .font(.body.weight(.semibold))
                            .accessibilityHidden(true)
                    }
                    Text(title)
                        .multilineTextAlignment(.center)
                }
            }
        }
        .buttonStyle(.rmSecondary(isLoading: isLoading))
        .disabled(isDisabled || isLoading)
        .accessibilityLabel(title)
        .accessibilityValue(isLoading ? "Loading" : "")
        .accessibilityAddTraits(.isButton)
    }
}

#Preview("SecondaryButton") {
    VStack(spacing: Spacing.l) {
        SecondaryButton("Alert now", systemImage: "bell.fill") {}
        SecondaryButton("Connecting", isLoading: true) {}
        SecondaryButton("Call 911", isDisabled: true) {}
    }
    .padding(Spacing.gutter)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.rm.void)
    .preferredColorScheme(.dark)
}
