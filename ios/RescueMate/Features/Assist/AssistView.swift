import SwiftUI

/// Placeholder. The voice assistant through `model.env.assistant`; the Eclipse follows its audio level.
struct AssistView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Text("Assist")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .eclipse(.voice(level: 0))
    }
}
