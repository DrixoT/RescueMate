import SwiftUI

// MARK: - PrimaryButtonStyle (DESIGN.md §2, §6)

/// Full-width 56 pt pink-filled primary action style. Spent at most once per screen.
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var isLoading: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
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
        .background {
            shape.fill(isPressed ? Color.rm.primaryPressedGradient : Color.rm.primaryGradient)
        }
        .overlay {
            shape
                .strokeBorder(
                    contrast == .increased ? Color.rm.textPrimary : Color.rm.lineStrong,
                    lineWidth: contrast == .increased ? Stroke.focus : Stroke.hairline
                )
                .allowsHitTesting(false)
        }
        .clipShape(shape)
        .scaleEffect(isPressed && !reduceMotion ? Motion.pressScale : 1.0)
        .opacity(isEnabled ? 1.0 : Metrics.disabledOpacity)
        .animation(Motion.resolved(Motion.press, reduceMotion: reduceMotion), value: isPressed)
        .animation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion), value: isLoading)
        .contentShape(shape)
    }
}

extension ButtonStyle where Self == PrimaryButtonStyle {
    static var rmPrimary: PrimaryButtonStyle { PrimaryButtonStyle() }

    static func rmPrimary(isLoading: Bool) -> PrimaryButtonStyle {
        PrimaryButtonStyle(isLoading: isLoading)
    }
}

// MARK: - PrimaryButton Convenience View

struct PrimaryButton: View {
    let title: String
    var systemImage: String? = nil
    var isLoading: Bool = false
    var isDisabled: Bool = false
    let action: () -> Void

    init(
        _ title: String,
        systemImage: String? = nil,
        isLoading: Bool = false,
        isDisabled: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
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
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.body.weight(.semibold))
                        .accessibilityHidden(true)
                }
                Text(title)
            }
        }
        .buttonStyle(.rmPrimary(isLoading: isLoading))
        .disabled(isDisabled || isLoading)
        .accessibilityLabel(title)
        .accessibilityValue(isLoading ? "Loading" : "")
        .accessibilityAddTraits(.isButton)
    }
}

#Preview("PrimaryButton") {
    VStack(spacing: Spacing.l) {
        PrimaryButton("Get protected") {}
        PrimaryButton("Sending alert", isLoading: true) {}
        PrimaryButton("Continue", isDisabled: true) {}
    }
    .padding(Spacing.gutter)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.rm.void)
    .preferredColorScheme(.dark)
}
