import SwiftUI

/// Placeholder. `EmergencyState.alerting`, and `.resolved` with outcome `.markedSafe`. "I'm safe" calls
/// `model.emergency.markSafe()`; offer a direct call when `state.canFallBackToDirectCall`.
struct AlertingView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Text("Alerting")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .eclipse(.alerting)
    }
}
