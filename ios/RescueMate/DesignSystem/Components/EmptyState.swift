import SwiftUI

/// Understated empty state: one calm line describing what will appear here, plus one action.
/// No illustrations, and no card: the action is a glass capsule, so it sits on the screen, never on glass
/// (DESIGN.md §4, §6).
struct EmptyState: View {
    let message: String
    let actionTitle: String?
    var actionSystemImage: String? = nil
    var isLoading: Bool = false
    var isDisabled: Bool = false
    let action: (() -> Void)?

    init(
        message: String,
        actionTitle: String? = nil,
        actionSystemImage: String? = nil,
        isLoading: Bool = false,
        isDisabled: Bool = false,
        action: (() -> Void)? = nil
    ) {
        self.message = message
        self.actionTitle = actionTitle
        self.actionSystemImage = actionSystemImage
        self.isLoading = isLoading
        self.isDisabled = isDisabled
        self.action = action
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            Text(message)
                .textStyle(.callout)
                .foregroundStyle(Color.rm.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if let actionTitle, let action {
                SecondaryButton(
                    actionTitle,
                    systemImage: actionSystemImage,
                    isLoading: isLoading,
                    isDisabled: isDisabled,
                    action: action
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

#Preview("EmptyState") {
    VStack(spacing: Spacing.l) {
        EmptyState(
            message: "Trusted contacts you add will be called in order during an alert.",
            actionTitle: "Add a contact",
            actionSystemImage: "person.badge.plus",
            action: {}
        )
        EmptyState(
            message: "Past alerts and check-ins will appear here once recorded."
        )
    }
    .padding(Spacing.gutter)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.rm.void)
    .preferredColorScheme(.dark)
}
