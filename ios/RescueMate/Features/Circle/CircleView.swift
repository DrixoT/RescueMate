import SwiftUI

/// Placeholder. The ordered circle in `model.data.contacts`; order is call order.
struct CircleView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Text("Circle")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .eclipse(.ambient)
    }
}
