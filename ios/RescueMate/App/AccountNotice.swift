import SwiftUI

/// The words for an emergency that waits for its account (`AppModel.accountNotice`). Names the account only by
/// what the phone already holds: the email of an account it just turned away, the name in the held details.
struct AccountNotice: Equatable {
    var title: String
    var detail: String

    init(heldOut: AuthUser?, ownerName: String?) {
        let owner = ownerName.flatMap { $0.isEmpty ? nil : "\($0)'s account" } ?? "the account it started on"
        if let heldOut {
            title = "Signed in with another account"
            detail = "\(heldOut.email ?? "That account") can't send or end this alert: it belongs to \(owner). "
                + "Sign in with that account."
        } else {
            title = "You're signed out"
            detail = "This iPhone can't reach RescueMate's servers about this alert until you sign in with \(owner)."
        }
    }
}

/// The notice above an emergency screen, with the one way back: the existing sign-in flow. The screen's own
/// actions, the direct calls included, stay where they are below it.
struct AccountNoticeCard: View {
    @Environment(\.colorSchemeContrast) private var contrast
    let notice: AccountNotice
    let signIn: () -> Void

    var body: some View {
        GlassCard(
            padding: Spacing.l,
            borderColor: contrast == .increased
                ? Color.rm.amber
                : Color.rm.amber.opacity(Metrics.wordmarkInnerGlowOpacity),
            elevated: true
        ) {
            VStack(alignment: .leading, spacing: Spacing.m) {
                TelemetryLabel(notice.title, color: Color.rm.amber, systemImage: "person.crop.circle.badge.exclamationmark")
                Text(notice.detail)
                    .textStyle(.footnote)
                    .foregroundStyle(Color.rm.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                SecondaryButton("Sign in", systemImage: "person.crop.circle", action: signIn)
            }
        }
        .padding(.horizontal, Spacing.gutter)
        .padding(.top, Spacing.s)
    }
}
