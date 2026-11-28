import SwiftUI

/// Placeholder. `EmergencyState.countdown`, and `.resolved` with outcome `.cancelled`. Slide to call
/// `model.emergency.imOK()`; "Alert now" calls `alertNow()`; `dismiss()` closes a resolved emergency.
struct CountdownView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Text("Countdown")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .eclipse(.countdown)
    }
}
