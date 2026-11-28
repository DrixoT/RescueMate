import SwiftUI

/// Placeholder. Sign in with Apple, Google or email through `model.env.auth`.
struct SignInView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Text("Sign in")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .eclipse(.horizon)
    }
}
