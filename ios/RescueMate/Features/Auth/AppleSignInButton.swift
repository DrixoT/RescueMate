import AuthenticationServices
import SwiftUI

/// System Sign in with Apple button (`ASAuthorizationAppleIDButton`) wired to `AuthService`
/// so preview and live auth providers share the exact native control with an inline loading state.
struct AppleSignInButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var isLoading: Bool = false
    var isDisabled: Bool = false
    let action: () -> Void

    private var effectivelyDisabled: Bool {
        isDisabled || isLoading
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.control, style: .continuous)

        ZStack {
            AppleIDSystemButtonRepresentable(
                isEnabled: !effectivelyDisabled,
                action: {
                    guard !effectivelyDisabled else { return }
                    action()
                }
            )
            .opacity(isLoading ? 0 : 1)
            .allowsHitTesting(!effectivelyDisabled)

            if isLoading {
                shape
                    .fill(Color.rm.textPrimary)
                    .overlay {
                        ProgressView()
                            .tint(Color.rm.void)
                            .accessibilityHidden(true)
                    }
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: Metrics.buttonHeight)
        .clipShape(shape)
        .opacity(isDisabled && !isLoading ? Metrics.disabledOpacity : 1.0)
        .animation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion), value: isLoading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Sign in with Apple")
        .accessibilityValue(isLoading ? "Loading" : "")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            guard !effectivelyDisabled else { return }
            action()
        }
    }
}

private struct AppleIDSystemButtonRepresentable: UIViewRepresentable {
    let isEnabled: Bool
    let action: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(action: action)
    }

    func makeUIView(context: Context) -> ASAuthorizationAppleIDButton {
        let button = ASAuthorizationAppleIDButton(type: .signIn, style: .white)
        button.cornerRadius = Radius.control
        button.addTarget(context.coordinator, action: #selector(Coordinator.didTap), for: .touchUpInside)
        return button
    }

    func updateUIView(_ uiView: ASAuthorizationAppleIDButton, context: Context) {
        context.coordinator.action = action
        uiView.isEnabled = isEnabled
        uiView.cornerRadius = Radius.control
    }

    final class Coordinator: NSObject {
        var action: () -> Void

        init(action: @escaping () -> Void) {
            self.action = action
        }

        @objc func didTap() {
            action()
        }
    }
}
