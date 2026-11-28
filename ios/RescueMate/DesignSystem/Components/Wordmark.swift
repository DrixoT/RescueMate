import SwiftUI

/// The RescueMate ring mark paired with `RESCUEMATE` in Orbitron (DESIGN.md §3, website `.logo`).
struct Wordmark: View {
    var showText: Bool = true

    var body: some View {
        HStack(spacing: Spacing.m) {
            ringMark
            if showText {
                Text("RESCUEMATE")
                    .textStyle(.wordmark)
                    .foregroundStyle(Color.rm.textPrimary)
                    // One line always: beside a status pill on a narrow phone it tightens, it never wraps.
                    .lineLimit(1)
                    .minimumScaleFactor(Metrics.wordmarkMinimumScale)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("RescueMate")
        .accessibilityAddTraits(.isHeader)
    }

    private var ringMark: some View {
        ZStack {
            // Subtle partial outer orbital arc matching the website emblem.
            Circle()
                .trim(from: 0.0, to: 0.5)
                .stroke(
                    Color.rm.pink.opacity(Metrics.wordmarkOrbitOpacity),
                    style: StrokeStyle(lineWidth: Stroke.hairline, lineCap: .round)
                )
                .frame(width: Metrics.wordmarkOrbitSize, height: Metrics.wordmarkOrbitSize)
                .rotationEffect(.degrees(-35))

            // Dark eclipse disc framed by the brand pink ring.
            Circle()
                .fill(Color.rm.void)
                .frame(width: Metrics.wordmarkRingSize, height: Metrics.wordmarkRingSize)
                .overlay {
                    Circle()
                        .strokeBorder(Color.rm.pink, lineWidth: Stroke.ring)
                }
                .overlay {
                    Circle()
                        .inset(by: Stroke.ring)
                        .strokeBorder(
                            Color.rm.pink.opacity(Metrics.wordmarkInnerGlowOpacity),
                            lineWidth: Stroke.hairline
                        )
                }
        }
        .frame(width: Metrics.wordmarkOrbitSize, height: Metrics.wordmarkOrbitSize)
        .accessibilityHidden(true)
    }
}

#Preview("Wordmark") {
    VStack(spacing: Spacing.xl) {
        Wordmark()
        Wordmark(showText: false)
    }
    .padding(Spacing.xl)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.rm.void)
    .preferredColorScheme(.dark)
}
