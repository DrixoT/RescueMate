import SwiftUI

/// Sign in with Apple as a custom button within Apple's guidelines (white fill, the Apple logo, the words
/// "Sign in with Apple"), so its label matches "Continue with Google": the same `headline` style in a button
/// of the same height and radius. The system button sizes its title from the button's height, which drew it
/// larger than every other choice on the screen.
struct AppleSignInButton: View {
    var isLoading: Bool = false
    var isDisabled: Bool = false
    let action: () -> Void

    var body: some View {
        Button {
            guard !isLoading else { return }
            action()
        } label: {
            HStack(spacing: Spacing.s) {
                Image(systemName: "apple.logo")
                    .font(.body.weight(.semibold))
                    .accessibilityHidden(true)
                Text("Sign in with Apple")
            }
        }
        .buttonStyle(AppleSignInButtonStyle(isLoading: isLoading))
        .disabled(isDisabled || isLoading)
        .accessibilityLabel("Sign in with Apple")
        .accessibilityValue(isLoading ? "Loading" : "")
    }
}

private struct AppleSignInButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let isLoading: Bool

    func makeBody(configuration: Configuration) -> some View {
        let isPressed = configuration.isPressed && isEnabled && !isLoading
        let shape = RoundedRectangle(cornerRadius: Radius.control, style: .continuous)

        ZStack {
            configuration.label
                .textStyle(.headline)
                .foregroundStyle(Color.rm.void)
                .multilineTextAlignment(.center)
                .opacity(isLoading ? 0 : 1)

            if isLoading {
                ProgressView()
                    .tint(Color.rm.void)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.vertical, Spacing.l)
        .frame(maxWidth: .infinity, minHeight: Metrics.buttonHeight)
        .background(shape.fill(Color.rm.textPrimary))
        .contentShape(shape)
        .scaleEffect(isPressed && !reduceMotion ? Motion.pressScale : 1.0)
        .opacity(isEnabled || isLoading ? (isPressed ? Metrics.pressedOpacity : 1.0) : Metrics.disabledOpacity)
        .animation(Motion.resolved(Motion.press, reduceMotion: reduceMotion), value: isPressed)
        .animation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion), value: isLoading)
    }
}
