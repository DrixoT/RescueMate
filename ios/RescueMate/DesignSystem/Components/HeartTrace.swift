import SwiftUI

/// Live heart-rate waveform rendered exclusively from real samples passed in (DESIGN.md §6, §10).
/// Never fabricates placeholder waves: when fewer than two samples exist, renders a quiet baseline.
struct HeartTrace: View {
    let samples: [Double]
    var tint: Color = Color.rm.pinkHot
    var height: CGFloat = Metrics.heartTraceHeight

    var body: some View {
        Canvas { context, size in
            let midY = size.height / 2
            var baseline = Path()
            baseline.move(to: CGPoint(x: 0, y: midY))
            baseline.addLine(to: CGPoint(x: size.width, y: midY))
            context.stroke(
                baseline,
                with: .color(Color.rm.textPrimary.opacity(Metrics.traceBaselineOpacity)),
                style: StrokeStyle(lineWidth: Stroke.hairline, dash: [Spacing.xs, Spacing.xs])
            )

            guard samples.count >= 2 else { return }

            let minSample = samples.min() ?? 0
            let maxSample = samples.max() ?? 1
            let span = max(maxSample - minSample, 1)
            let verticalInset = Spacing.s
            let usableHeight = max(1, size.height - verticalInset * 2)
            let trailingInset = Metrics.heartTraceDotSize
            let usableWidth = max(1, size.width - trailingInset)
            let stepX = usableWidth / CGFloat(samples.count - 1)

            let points: [CGPoint] = samples.enumerated().map { index, value in
                let normalized = CGFloat((value - minSample) / span)
                let x = CGFloat(index) * stepX
                let y = size.height - verticalInset - normalized * usableHeight
                return CGPoint(x: x, y: y)
            }

            var waveform = Path()
            waveform.move(to: points[0])
            for index in 1..<points.count {
                let previous = points[index - 1]
                let current = points[index]
                let midPoint = CGPoint(
                    x: (previous.x + current.x) / 2,
                    y: (previous.y + current.y) / 2
                )
                waveform.addQuadCurve(to: midPoint, control: previous)
            }
            if let last = points.last {
                waveform.addLine(to: last)
            }

            context.stroke(
                waveform,
                with: .color(tint),
                style: StrokeStyle(
                    lineWidth: Stroke.ring,
                    lineCap: .round,
                    lineJoin: .round
                )
            )

            if let last = points.last {
                let dotRect = CGRect(
                    x: last.x - Metrics.heartTraceDotSize / 2,
                    y: last.y - Metrics.heartTraceDotSize / 2,
                    width: Metrics.heartTraceDotSize,
                    height: Metrics.heartTraceDotSize
                )
                context.fill(Path(ellipseIn: dotRect), with: .color(tint))
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

#Preview("HeartTrace") {
    VStack(spacing: Spacing.l) {
        HeartTrace(samples: [68, 70, 69, 73, 71, 72, 74, 72, 71, 72])
        HeartTrace(samples: [122, 128, 134, 139, 142, 138, 145], tint: Color.rm.pink)
        HeartTrace(samples: [])
    }
    .padding(Spacing.gutter)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.rm.void)
    .preferredColorScheme(.dark)
}
