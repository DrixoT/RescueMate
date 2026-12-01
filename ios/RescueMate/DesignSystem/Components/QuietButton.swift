import SwiftUI

// MARK: - QuietButtonStyle (DESIGN.md §6)

/// Low-emphasis text-only action in `textSecondary` with a guaranteed 44 pt hit target.
struct QuietButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var isLoading: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        let isPressed = configuration.isPressed && isEnabled && !isLoading

        ZStack {
            configuration.label
                .textStyle(.headline)
                .foregroundStyle(isPressed ? Color.rm.textPrimary : Color.rm.textSecondary)
                .multilineTextAlignment(.center)
                .opacity(isLoading ? 0 : 1)

            if isLoading {
                ProgressView()
                    .tint(Color.rm.textSecondary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, Spacing.l)
        .padding(.vertical, Spacing.s)
        .frame(minWidth: Metrics.minHitTarget, minHeight: Metrics.minHitTarget)
        .scaleEffect(isPressed && !reduceMotion ? Motion.pressScale : 1.0)
        .opacity(isEnabled ? (isPressed ? Metrics.pressedOpacity : 1.0) : Metrics.disabledOpacity)
        .animation(Motion.resolved(Motion.press, reduceMotion: reduceMotion), value: isPressed)
        .animation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion), value: isLoading)
        .contentShape(Rectangle())
    }
}

extension ButtonStyle where Self == QuietButtonStyle {
    static var rmQuiet: QuietButtonStyle { QuietButtonStyle() }

    static func rmQuiet(isLoading: Bool) -> QuietButtonStyle {
        QuietButtonStyle(isLoading: isLoading)
    }
}

// MARK: - QuietButton Convenience View

struct QuietButton: View {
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
                        .font(.callout.weight(.medium))
                        .accessibilityHidden(true)
                }
                Text(title)
            }
        }
        .buttonStyle(.rmQuiet(isLoading: isLoading))
        .disabled(isDisabled || isLoading)
        .accessibilityLabel(title)
        .accessibilityValue(isLoading ? "Loading" : "")
        .accessibilityAddTraits(.isButton)
    }
}

#Preview("QuietButton") {
    VStack(spacing: Spacing.m) {
        QuietButton("Continue with email") {}
        QuietButton("Signing in", isLoading: true) {}
        QuietButton("Skip for now", isDisabled: true) {}
    }
    .padding(Spacing.gutter)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.rm.void)
    .preferredColorScheme(.dark)
}
