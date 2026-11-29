import SwiftUI

/// The only gesture that cancels an active emergency countdown (DESIGN.md §6, §9, §10).
/// Tracks the finger 1:1 with soft rubber-banding at both track boundaries and springs home
/// on incomplete release. A tap can never cancel by accident.
/// Exposes an "I'm OK" accessibility action for VoiceOver, Switch Control, and Voice Control.
struct SlideToCancel: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    let label: String
    let accessibilityActionLabel: String
    let isLoading: Bool
    let isDisabled: Bool
    let onCancel: () -> Void

    @State private var thumbOffset: CGFloat = 0
    @State private var isDragging = false
    @State private var hasCompleted = false
    @State private var isConfirmingFromKeyboard = false

    init(
        label: String = "Slide if you're OK",
        accessibilityActionLabel: String = "I'm OK",
        isLoading: Bool = false,
        isDisabled: Bool = false,
        onCancel: @escaping () -> Void
    ) {
        self.label = label
        self.accessibilityActionLabel = accessibilityActionLabel
        self.isLoading = isLoading
        self.isDisabled = isDisabled
        self.onCancel = onCancel
    }

    private var isInteractive: Bool {
        !isDisabled && !isLoading && !hasCompleted
    }

    var body: some View {
        GeometryReader { proxy in
            let trackWidth = proxy.size.width
            let thumbSize = Metrics.sliderThumbSize
            let inset = Metrics.sliderThumbInset
            let maxTravel = max(1, trackWidth - thumbSize - inset * 2)
            let progress = min(max(thumbOffset / maxTravel, 0), 1)
            let trackShape = Capsule(style: .continuous)

            ZStack(alignment: .leading) {
                // Smoked-glass track (opaque `ink` under Reduce Transparency).
                trackBackground(shape: trackShape, progress: progress)

                // Track label + directional cue fading smoothly ahead of the thumb.
                trackLabel(progress: progress)
                    .padding(.leading, thumbSize + inset + Spacing.m)
                    .padding(.trailing, Spacing.xl)

                // Draggable concentric thumb.
                thumb(size: thumbSize, progress: progress)
                    .offset(x: inset + thumbOffset)
                    .gesture(dragGesture(maxTravel: maxTravel, thumbSize: thumbSize))
            }
            .frame(maxWidth: .infinity, minHeight: Metrics.sliderTrackHeight)
            .clipShape(trackShape)
            .overlay {
                trackShape
                    .strokeBorder(
                        borderColor(progress: progress),
                        lineWidth: contrast == .increased ? Stroke.focus : Stroke.hairline
                    )
                    .allowsHitTesting(false)
            }
            .opacity(isDisabled ? Metrics.disabledOpacity : 1.0)
        }
        .frame(height: Metrics.sliderTrackHeight)
        // Full Keyboard Access: focusable; Return or Space asks first, because a key press is not a slide.
        .focusable(isInteractive)
        .onKeyPress(keys: [.return, .space]) { _ in
            guard isInteractive else { return .ignored }
            isConfirmingFromKeyboard = true
            return .handled
        }
        .confirmationDialog(label, isPresented: $isConfirmingFromKeyboard, titleVisibility: .visible) {
            Button(accessibilityActionLabel) { commitCancellation(maxTravel: nil) }
            Button("Not now", role: .cancel) {}
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(isLoading ? "Cancelling" : hasCompleted ? "Cancelled" : "")
        .accessibilityHint("Activate the \(accessibilityActionLabel) action to cancel the emergency countdown")
        .accessibilityAction(named: accessibilityActionLabel) {
            guard isInteractive else { return }
            commitCancellation(maxTravel: nil)
        }
    }

    private func trackBackground(shape: Capsule, progress: CGFloat) -> some View {
        ZStack {
            if reduceTransparency {
                shape.fill(Color.rm.ink)
            } else {
                shape.fill(.thinMaterial)
                shape.fill(Color.rm.inkElevated)
            }

            // Subtle confirmation tint grows as the user commits across the track.
            shape
                .fill(Color.rm.signalSoft.opacity(Double(progress)))
        }
    }

    private func trackLabel(progress: CGFloat) -> some View {
        HStack(spacing: Spacing.s) {
            if isLoading {
                ProgressView()
                    .tint(Color.rm.textSecondary)
            } else {
                Text(label)
                    .textStyle(.headline)
                    .foregroundStyle(Color.rm.textSecondary)
                    // One line at the standard sizes; a second once the text is too large to shrink into one.
                    .lineLimit(dynamicTypeSize >= .xxLarge ? 2 : 1)
                    .minimumScaleFactor(0.7)
                    // The track's height is fixed, so the label stops growing where two lines still fit.
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                Spacer(minLength: Spacing.xs)
                Image(systemName: "chevron.right.2")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(
                        Color.rm.textTertiary.opacity(Metrics.sliderChevronsRestOpacity)
                    )
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(isLoading ? 1.0 : max(0, 1.0 - Double(progress) * 1.6))
    }

    private func thumb(size: CGFloat, progress: CGFloat) -> some View {
        let isNearComplete = progress >= Metrics.sliderCompleteThreshold || hasCompleted
        return ZStack {
            Circle()
                .fill(isNearComplete ? Color.rm.signal : Color.rm.textPrimary)

            Image(systemName: isNearComplete ? "checkmark" : "chevron.right")
                .font(.headline.weight(.bold))
                .foregroundStyle(Color.rm.void)
                .contentTransition(.symbolEffect(.replace))
                // The thumb's size is fixed, so its glyph stops growing where the label does.
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        }
        .frame(width: size, height: size)
        .scaleEffect(isDragging && !reduceMotion ? Motion.pressScale : 1.0)
        .animation(Motion.resolved(Motion.press, reduceMotion: reduceMotion), value: isDragging)
        .animation(Motion.resolved(Motion.press, reduceMotion: reduceMotion), value: isNearComplete)
    }

    private func borderColor(progress: CGFloat) -> Color {
        if contrast == .increased {
            return progress >= Metrics.sliderCompleteThreshold
                ? Color.rm.signal
                : Color.rm.lineHighContrast
        }
        return progress >= Metrics.sliderCompleteThreshold
            ? Color.rm.signal
            : Color.rm.lineStrong
    }

    private func dragGesture(maxTravel: CGFloat, thumbSize: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: Spacing.s)
            .onChanged { value in
                guard isInteractive else { return }
                if !isDragging {
                    isDragging = true
                }
                let raw = value.translation.width
                if raw < 0 {
                    thumbOffset = Motion.rubberBand(overshoot: raw, dimension: thumbSize)
                } else if raw > maxTravel {
                    let overshoot = raw - maxTravel
                    thumbOffset = maxTravel + Motion.rubberBand(overshoot: overshoot, dimension: thumbSize)
                } else {
                    thumbOffset = raw
                }
            }
            .onEnded { value in
                guard isInteractive else { return }
                isDragging = false
                let effectiveProgress = value.translation.width / maxTravel
                let movedEnough = value.translation.width > thumbSize
                if movedEnough && effectiveProgress >= Metrics.sliderCompleteThreshold {
                    commitCancellation(maxTravel: maxTravel)
                } else {
                    withAnimation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion)) {
                        thumbOffset = 0
                    }
                }
            }
    }

    private func commitCancellation(maxTravel: CGFloat?) {
        hasCompleted = true
        Haptics.shared.cancelled()
        if let maxTravel {
            withAnimation(Motion.resolved(Motion.press, reduceMotion: reduceMotion)) {
                thumbOffset = maxTravel
            }
        }
        onCancel()
    }
}

#Preview("SlideToCancel") {
    struct PreviewHost: View {
        @State private var cancelled = false

        var body: some View {
            VStack(spacing: Spacing.xl) {
                SlideToCancel(
                    label: cancelled ? "Cancelled" : "Slide if you're OK",
                    onCancel: { cancelled = true }
                )
                SlideToCancel(label: "Cancelling", isLoading: true, onCancel: {})
                SlideToCancel(label: "Disabled", isDisabled: true, onCancel: {})
                if cancelled {
                    QuietButton("Reset") { cancelled = false }
                }
            }
            .padding(Spacing.gutter)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.rm.void)
            .preferredColorScheme(.dark)
        }
    }
    return PreviewHost()
}
