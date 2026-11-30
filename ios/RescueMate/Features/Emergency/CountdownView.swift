import RescueMateCore
import SwiftUI
import UIKit

/// Phase 1 emergency countdown and its resolved cancelled state (DESIGN.md §7.5).
/// Reads remaining time strictly from the machine's absolute deadline via `TimelineView`,
/// drives one shockwave, haptic tick, and rising synthesised tone per second, and stops
/// all sound immediately on cancel or alert-now.
struct CountdownView: View {
    @Environment(AppModel.self) private var model
    @Environment(EclipseController.self) private var eclipse
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var alarm = EmergencyAlarmAudio()
    @State private var lastTickSecond: Int?
    @State private var hasAnnouncedStart = false

    private var eclipseState: EclipseState {
        switch model.emergency.state {
        case .countdown(let event, let deadline, _):
            // At accessibility sizes the text stacks through the orb's height, so the screen takes the
            // calm sky and every line sits on clean dark.
            return dynamicTypeSize.isAccessibilitySize
                ? .ambient
                : .countdown(start: event.triggeredAt, deadline: deadline)
        case .resolved:
            // The cancelled screen stacks from the top at accessibility sizes, on the same calm sky.
            if dynamicTypeSize.isAccessibilitySize { return .ambient }
            return cancelledDelivery.resolvedEclipse()
        case .alerting:
            return .alerting
        case .idle:
            return model.data.settings.isProtectionOn
                ? .guarding(heartRate: model.emergency.heartRate.map { Double($0.bpm) })
                : .paused
        }
    }

    var body: some View {
        ZStack {
            switch model.emergency.state {
            case .countdown(let event, let deadline, let remote):
                activeCountdownView(event: event, deadline: deadline, remote: remote)
                    .transition(.handOff(reduceMotion: reduceMotion))
            case .resolved(_, .cancelled, _, _):
                cancelledView
                    .transition(.handOff(reduceMotion: reduceMotion))
            default:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .eclipse(eclipseState)
        .animation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion), value: isResolved)
        .onChange(of: isResolved) { _, resolved in
            if resolved {
                alarm.stop()
            }
        }
        .onDisappear {
            alarm.stop()
        }
    }

    private var isResolved: Bool {
        if case .resolved = model.emergency.state { return true }
        return false
    }

    // MARK: - Active Countdown

    private func activeCountdownView(
        event: EmergencyEvent,
        deadline: Date,
        remote: RemoteStatus
    ) -> some View {
        let hasNobodyToAlert = remote == .noCircle
        // The length this countdown was given (10 s for a held SOS, the set length for a fall or heart
        // rate), not the setting, so the tone's rise always spans the real countdown.
        let total = max(1, Int(deadline.timeIntervalSince(event.triggeredAt).rounded()))

        // Ticks fall on the deadline's own whole seconds, so the numerals change on the same frame as the rim
        // ticks (which read the same deadline); the small epsilon keeps a boundary from reading one high.
        let secondBoundaries = deadline.addingTimeInterval(-ceil(deadline.timeIntervalSince(event.triggeredAt)))
        return TimelineView(.periodic(from: secondBoundaries, by: 1)) { context in
            let remaining = max(0, Int(ceil(deadline.timeIntervalSince(context.date) - Motion.countdownBoundaryEpsilon)))

            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    accessibleCountdownLayout(
                        event: event,
                        remaining: remaining,
                        remote: remote,
                        hasNobodyToAlert: hasNobodyToAlert
                    )
                } else {
                    orbAlignedCountdownLayout(
                        event: event,
                        remaining: remaining,
                        remote: remote,
                        hasNobodyToAlert: hasNobodyToAlert
                    )
                }
            }
            .onAppear {
                handleTickIfNeeded(remaining: remaining, total: total, event: event, hasNobodyToAlert: hasNobodyToAlert)
                if ResolvedDemo.delivery != nil { model.emergency.imOK() }
            }
            .onChange(of: remaining) { _, next in
                handleTickIfNeeded(remaining: next, total: total, event: event, hasNobodyToAlert: hasNobodyToAlert)
            }
        }
    }

    /// Aligns `CountdownNumerals` directly to the Eclipse countdown orb centre (`EclipseGeometry`)
    /// so the numerals stay centred inside the expanding 86%-width orb on every iPhone size.
    /// The outer reader keeps the real safe-area insets (status bar, home indicator); the inner one fills the
    /// screen, so its own size is the Eclipse's space. Neither reads a global frame, which moves while the
    /// layer arrives: the screen lays out at rest from its first frame and only its opacity changes.
    private func orbAlignedCountdownLayout(
        event: EmergencyEvent,
        remaining: Int,
        remote: RemoteStatus,
        hasNobodyToAlert: Bool
    ) -> some View {
        GeometryReader { safe in
            let insets = safe.safeAreaInsets
            orbAlignedContent(
                event: event,
                remote: remote,
                remaining: remaining,
                hasNobodyToAlert: hasNobodyToAlert,
                topSafe: insets.top,
                bottomSafe: insets.bottom
            )
        }
    }

    private func orbAlignedContent(
        event: EmergencyEvent,
        remote: RemoteStatus,
        remaining: Int,
        hasNobodyToAlert: Bool,
        topSafe: CGFloat,
        bottomSafe: CGFloat
    ) -> some View {
        GeometryReader { screen in
            let orbCenter = EclipseGeometry.countdownOrbCenter(in: screen.size)
            let orbDiameter = EclipseGeometry.countdownOrbDiameter(in: screen.size)
            let orbTop = orbCenter.y - orbDiameter / 2
            let orbBottom = orbCenter.y + orbDiameter / 2
            // The title always clears the call control above it, whether or not that control shows.
            let titleFloor = topSafe + Spacing.s + Metrics.minHitTarget + Spacing.xxl

            ZStack(alignment: .top) {
                // Emergency services stay one tap away; the countdown never has to be waited out. It sits
                // below the status bar where Guard's status pill sits.
                if !hasNobodyToAlert {
                    callControl
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.horizontal, Spacing.gutter)
                        .padding(.top, topSafe + Spacing.s)
                }

                // Header positioned cleanly above the countdown orb rim: one telemetry line in glass.
                countdownHeader(hasNobodyToAlert: hasNobodyToAlert)
                .padding(.horizontal, Spacing.gutter)
                .frame(maxWidth: .infinity)
                .position(
                    x: screen.size.width / 2,
                    y: max(titleFloor, orbTop - Spacing.section)
                )

                // Numerals centred strictly inside the Eclipse countdown orb.
                CountdownNumerals(
                    seconds: remaining,
                    showScrim: true,
                    announceMilestones: true
                )
                .position(orbCenter)

                // Reason & server acknowledgement below the orb rim, above the controls.
                VStack(spacing: Spacing.s) {
                    reasonAndStatusBlock(event: event, remote: remote)
                }
                .padding(.horizontal, Spacing.gutter)
                .frame(maxWidth: .infinity)
                .offset(y: orbBottom + Spacing.l)

                // Bottom emergency controls.
                VStack(spacing: Spacing.m) {
                    bottomControls(hasNobodyToAlert: hasNobodyToAlert)
                }
                .padding(.horizontal, Spacing.gutter)
                .padding(.top, Spacing.xl)
                .padding(.bottom, bottomSafe + Spacing.l)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .background(alignment: .bottom) {
                    EclipseScrim(placement: .bottom)
                        .frame(height: bottomSafe + Metrics.scrimEdgeHeight * 1.6)
                        .ignoresSafeArea(edges: .bottom)
                }
            }
            .frame(width: screen.size.width, height: screen.size.height)
            .background(alignment: .top) {
                EclipseScrim(placement: .top)
                    .frame(height: topSafe + Metrics.scrimEdgeHeight)
            }
        }
        .ignoresSafeArea()
    }

    /// Scrolling layout for AX1–AX5 on the calm sky: the title, the numerals, the reason and the reassurance
    /// stack on clean dark above the pinned controls, which sit on opaque black. The spacing is tight so the
    /// reassurance fits above the slide at AX5, and the bar's top padding clears its fade's feather.
    private func accessibleCountdownLayout(
        event: EmergencyEvent,
        remaining: Int,
        remote: RemoteStatus,
        hasNobodyToAlert: Bool
    ) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: Spacing.m) {
                if !hasNobodyToAlert {
                    callControl
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }

                Text(hasNobodyToAlert ? "Emergency countdown" : "Alerting your circle in")
                    .textStyle(.sectionTitle)
                    .foregroundStyle(Color.rm.textPrimary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)

                CountdownNumerals(
                    seconds: remaining,
                    showScrim: true,
                    announceMilestones: true
                )

                reasonAndStatusBlock(event: event, remote: remote)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, Spacing.gutter)
            .padding(.top, Spacing.s)
            .padding(.bottom, Spacing.l)
        }
        .scrollContentBackground(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .pinnedBottomBar {
            VStack(spacing: Spacing.m) {
                bottomControls(hasNobodyToAlert: hasNobodyToAlert)
            }
            .padding(.horizontal, Spacing.gutter)
            .padding(.top, Spacing.xxl)
            .padding(.bottom, Spacing.l)
        }
    }

    @ViewBuilder
    private func reasonAndStatusBlock(event: EmergencyEvent, remote: RemoteStatus) -> some View {
        VStack(spacing: Spacing.s) {
            Text(event.kind.selfReason)
                .textStyle(.sectionTitle)
                .foregroundStyle(Color.rm.textPrimary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            switch remote {
            case .confirmed:
                Text(
                    dynamicTypeSize.isAccessibilitySize
                        ? "Alerting at zero, even if you leave the app."
                        : "Your circle will be alerted at zero even if you leave the app."
                )
                .textStyle(.footnote)
                .foregroundStyle(Color.rm.textTertiary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            case .pending:
                Text("Connecting to our servers. Your countdown is running on this iPhone.")
                    .textStyle(.footnote)
                    .foregroundStyle(Color.rm.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

            case .failing:
                Text(
                    model.isOnline
                        ? "Still connecting to our servers. Your countdown is running on this iPhone."
                        : "You're offline. Your countdown is running on this iPhone."
                )
                .textStyle(.footnote)
                .foregroundStyle(Color.rm.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            case .refused(let refusal):
                HStack(alignment: .top, spacing: Spacing.xs) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.rm.amber)
                        .accessibilityHidden(true)
                    Text(refusal.message)
                        .textStyle(.footnote)
                        .foregroundStyle(Color.rm.amber)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }

            case .noCircle:
                HStack(alignment: .top, spacing: Spacing.xs) {
                    Image(systemName: "person.slash.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.rm.amber)
                        .accessibilityHidden(true)
                    Text("No one is in your circle. Call \(model.emergencyNumber) if you need help.")
                        .textStyle(.footnote)
                        .foregroundStyle(Color.rm.amber)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            // The deadline notification could not be scheduled: say so while it matters, during the countdown,
            // when the circle will be alerted at zero.
            let alertsAtZero = switch remote {
            case .noCircle, .refused: false
            case .pending, .confirmed, .failing: true
            }
            if model.emergency.isDeadlineNotificationMissing, alertsAtZero {
                HStack(alignment: .top, spacing: Spacing.xs) {
                    Image(systemName: "bell.slash.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.rm.amber)
                        .accessibilityHidden(true)
                    Text("If you leave the app, you won't be notified when your circle is alerted.")
                        .textStyle(.footnote)
                        .foregroundStyle(Color.rm.amber)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s)
        .eclipseScrim(.radial)
    }

    /// "Alerting your circle in" as one live telemetry capsule, the way Guard's status reads.
    private func countdownHeader(hasNobodyToAlert: Bool) -> some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: hasNobodyToAlert ? "timer" : "dot.radiowaves.left.and.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.rm.ember)
                .accessibilityHidden(true)
            Text(hasNobodyToAlert ? "Emergency countdown" : "Alerting your circle in")
                .textStyle(.telemetryLarge)
                .foregroundStyle(Color.rm.textPrimary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, Spacing.l)
        .padding(.vertical, Spacing.s)
        .glassCapsule()
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    /// Calling emergency services silences the countdown's tone; the countdown itself keeps running. It stops
    /// growing where the slide's label does, so no action on this screen is louder than "Slide if you're OK".
    private var callControl: some View {
        EmergencyCallButton(number: model.emergencyNumber) {
            alarm.stop()
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    @ViewBuilder
    private func bottomControls(hasNobodyToAlert: Bool) -> some View {
        SlideToCancel(
            label: "Slide if you're OK",
            accessibilityActionLabel: "I'm OK"
        ) {
            alarm.stop()
            model.emergency.imOK()
        }

        // Under the slide, and never louder than it: this button stops growing where the slide's label does.
        Group {
            if hasNobodyToAlert {
                SecondaryButton("Call \(model.emergencyNumber)", systemImage: "phone.fill") {
                    alarm.stop()
                    Haptics.shared.selection()
                    if let url = EmergencyHelpers.phoneURL(for: model.emergencyNumber) {
                        openURL(url)
                    }
                }
            } else {
                SecondaryButton("Alert now") {
                    alarm.stop()
                    Haptics.shared.selection()
                    model.emergency.alertNow()
                }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    // MARK: - Per-Second Pulse, Haptic, Audio & Announcement

    private func handleTickIfNeeded(
        remaining: Int,
        total: Int,
        event: EmergencyEvent,
        hasNobodyToAlert: Bool
    ) {
        if !hasAnnouncedStart {
            hasAnnouncedStart = true
            let intro = hasNobodyToAlert
                ? "Emergency countdown, \(remaining) seconds. No one is in your circle."
                : "Alerting your circle in \(remaining) seconds. \(event.kind.selfReason)."
            UIAccessibility.post(notification: .announcement, argument: intro)
        }

        guard remaining > 0, lastTickSecond != remaining else { return }
        lastTickSecond = remaining

        // The calm sky of the accessibility layout has no orb to send a shockwave from.
        if !dynamicTypeSize.isAccessibilitySize { eclipse.pulse() }
        Haptics.shared.countdownTick(isFinalTen: remaining <= Metrics.countdownUrgentThreshold)
        alarm.tick(remaining: remaining, total: total)
    }

    // MARK: - Resolved (Cancelled)

    private var cancelledDelivery: ResolutionDelivery {
        ResolvedDemo.delivery ?? model.emergency.state.resolutionDelivery ?? .sending
    }

    private var cancelledCopy: ResolvedCopy {
        ResolvedCopy.cancelled(cancelledDelivery, isProtectionOn: model.data.settings.isProtectionOn)
    }

    private var cancelledView: some View {
        ResolvedEmergencyView(copy: cancelledCopy) {
            model.emergency.dismiss()
        } actions: {
            EmptyView()
        }
        .onAppear { alarm.stop() }
    }
}

// MARK: - Previews

#Preview("Countdown · Active") {
    CountdownView()
        .previewApp(.countdown)
}

#Preview("Countdown · AX3") {
    CountdownView()
        .previewApp(.countdown)
        .environment(\.dynamicTypeSize, .accessibility3)
}
