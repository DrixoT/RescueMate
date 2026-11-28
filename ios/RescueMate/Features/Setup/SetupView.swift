import SwiftUI

/// Placeholder. You, medical details, your circle, permissions; ends with `AppModel.completeSetup()`.
struct SetupView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Text("Setup")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .eclipse(.ambient)
    }
}
