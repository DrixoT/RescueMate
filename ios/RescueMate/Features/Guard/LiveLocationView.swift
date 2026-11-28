import SwiftUI

/// Placeholder. Pushed from Guard as `GuardRoute.liveLocation`.
struct LiveLocationView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Text("Live location")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .eclipse(.ambient)
    }
}
