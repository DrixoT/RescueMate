import SwiftUI
import UIKit

/// Large countdown display centred inside the countdown Eclipse orb (DESIGN.md §3, §5, §9).
/// Digits change at once, with no roll or blur: this is the one value that must read instantly. It
/// announces VoiceOver milestones automatically.
struct CountdownNumerals: View {
    let seconds: Int
    var showScrim: Bool = true
    var announceMilestones: Bool = true

    private var clampedSeconds: Int {
        max(0, seconds)
    }

    private var formattedText: String {
        String(clampedSeconds) // "6", not "06": a count of seconds, read faster without padding
    }

    var body: some View {
        Text(formattedText)
            .textStyle(.countdown)
            // Always white: over the countdown's own plasma, any tint costs contrast at the worst moment.
            .foregroundStyle(Color.rm.textPrimary)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .padding(.horizontal, Spacing.xl)
            .padding(.vertical, Spacing.l)
            .background {
                if showScrim {
                    EclipseScrim(placement: .radial)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(clampedSeconds) \(clampedSeconds == 1 ? "second" : "seconds") remaining")
            .accessibilityAddTraits(.updatesFrequently)
            .onChange(of: clampedSeconds) { _, newValue in
                guard announceMilestones, newValue > 0 else { return }
                let shouldAnnounce = newValue <= Metrics.countdownUrgentThreshold || newValue % 10 == 0
                if shouldAnnounce {
                    let unit = newValue == 1 ? "second" : "seconds"
                    UIAccessibility.post(
                        notification: .announcement,
                        argument: "\(newValue) \(unit)"
                    )
                }
            }
    }
}

#Preview("CountdownNumerals") {
    VStack(spacing: Spacing.section) {
        CountdownNumerals(seconds: 42, announceMilestones: false)
        CountdownNumerals(seconds: 8, announceMilestones: false)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.rm.void)
    .preferredColorScheme(.dark)
}
