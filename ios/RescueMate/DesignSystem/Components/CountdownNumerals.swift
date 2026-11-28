import SwiftUI
import UIKit

/// Large Orbitron countdown display centred inside the countdown Eclipse orb (DESIGN.md §3, §5, §9).
/// Uses a numeric content transition so digits roll individually without fading the whole label,
/// turns `ember` in the last 10 seconds, and announces VoiceOver milestones automatically.
struct CountdownNumerals: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let seconds: Int
    var showScrim: Bool = true
    var announceMilestones: Bool = true

    private var clampedSeconds: Int {
        max(0, seconds)
    }

    private var isUrgent: Bool {
        clampedSeconds <= Metrics.countdownUrgentThreshold
    }

    private var formattedText: String {
        String(format: "%02d", clampedSeconds)
    }

    var body: some View {
        Text(formattedText)
            .textStyle(.countdown)
            .foregroundStyle(isUrgent ? Color.rm.ember : Color.rm.textPrimary)
            .contentTransition(.numericText(countsDown: true))
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .padding(.horizontal, Spacing.xl)
            .padding(.vertical, Spacing.l)
            .background {
                if showScrim {
                    EclipseScrim(placement: .radial)
                }
            }
            .animation(
                Motion.resolved(Motion.press, reduceMotion: reduceMotion),
                value: clampedSeconds
            )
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
