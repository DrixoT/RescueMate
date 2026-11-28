import SwiftUI

/// Placeholder. Medical ID, sensor, detection settings, history, account.
struct YouView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Text("You")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .eclipse(.ambient)
    }
}
