import SwiftUI

/// Placeholder. Three pages ending in "Get protected" (`AppModel.completeOnboarding()`).
struct OnboardingView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Text("Onboarding")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .eclipse(.horizon)
    }
}
