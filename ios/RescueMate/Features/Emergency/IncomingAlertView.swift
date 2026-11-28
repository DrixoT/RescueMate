import SwiftUI

/// Placeholder. Someone in the circle needs help: their name, the reason, their live position, Call and
/// Directions. Closing it sets `model.incomingAlert` to `nil`.
struct IncomingAlertView: View {
    @Environment(AppModel.self) private var model
    let alert: IncomingAlert

    var body: some View {
        Text("\(alert.senderName) needs help")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .eclipse(.alerting)
    }
}
