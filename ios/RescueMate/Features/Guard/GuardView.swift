import SwiftUI

/// Placeholder. Home. The orb is the SOS control (`model.emergency.triggerSOS()`); readiness from
/// `model.readiness`.
struct GuardView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Text("Guard")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .eclipse(eclipseState)
    }

    private var eclipseState: EclipseState {
        guard model.data.settings.isProtectionOn else { return .paused }
        return .guarding(heartRate: model.emergency.heartRate.map { Double($0.bpm) })
    }
}
