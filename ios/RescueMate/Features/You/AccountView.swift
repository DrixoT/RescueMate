import SwiftUI

/// Who is signed in, signing out, and deleting the account. Both say exactly what happens before they do it.
struct AccountView: View {
    @Environment(AppModel.self) private var model

    private enum Action { case signOut, delete }
    @State private var confirming: Action?
    @State private var running: Action?
    @State private var error: String?

    private var user: AuthUser? {
        if case .signedIn(let user) = model.session { user } else { nil }
    }

    var body: some View {
        ScreenScaffold(title: "Account") {
            VStack(alignment: .leading, spacing: Spacing.xxl) {
                GlassCard {
                    VStack(alignment: .leading, spacing: Spacing.s) {
                        TelemetryLabel(user == nil ? "Not signed in" : "Signed in")
                        if let user {
                            Text(user.name ?? user.email ?? "Your account")
                                .textStyle(.sectionTitle)
                                .foregroundStyle(Color.rm.textPrimary)
                            if let email = user.email, user.name != nil {
                                Text(email)
                                    .textStyle(.callout)
                                    .foregroundStyle(Color.rm.textSecondary)
                            }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)

                VStack(spacing: Spacing.m) {
                    SecondaryButton("Sign out", systemImage: "rectangle.portrait.and.arrow.right",
                                    isLoading: running == .signOut, isDisabled: running != nil) { confirming = .signOut }
                    QuietButton("Delete account", systemImage: "trash", isLoading: running == .delete,
                                isDisabled: running != nil) { confirming = .delete }
                }

                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .textStyle(.footnote)
                        .foregroundStyle(Color.rm.amber)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .alert("Sign out?", isPresented: isConfirming(.signOut)) {
            Button("Sign out", role: .destructive) { run(.signOut) }
        } message: {
            Text("Your profile, medical details, circle and history are removed from this iPhone, and protection "
                 + "stops until you sign in again.")
        }
        .alert("Delete your account?", isPresented: isConfirming(.delete)) {
            Button("Delete account", role: .destructive) { run(.delete) }
        } message: {
            Text("This permanently deletes your account, your profile, your medical details, your circle and your "
                 + "emergency history, here and in your account. Your circle isn't told. You can't undo this.")
        }
        .eclipse(.ambient)
    }

    private func isConfirming(_ action: Action) -> Binding<Bool> {
        Binding(get: { confirming == action }, set: { if !$0 { confirming = nil } })
    }

    private func run(_ action: Action) {
        error = nil
        running = action
        Task {
            defer { running = nil }
            do {
                switch action {
                case .signOut: try await model.signOut()
                case .delete: try await model.deleteAccount()
                }
            } catch is CancellationError {
                // Closing the Sign in with Apple sheet that deletion asks for cancels it; nothing changed.
            } catch {
                self.error = error.localizedDescription
                Haptics.shared.error()
            }
        }
    }
}

#Preview {
    NavigationStack { AccountView() }.previewApp(.you)
}
