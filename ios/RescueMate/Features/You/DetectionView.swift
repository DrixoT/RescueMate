import RescueMateCore
import SwiftUI

/// Protection, fall detection and the countdown length. Each switch changes what the app actually does.
struct DetectionView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Namespace private var countdownSelection

    /// Every option stays within 30…900 s: the backend refuses a deadline more than 15 minutes ahead.
    private static let countdowns = [30, 60, 90]

    private var settings: AppSettings { model.data.settings }

    var body: some View {
        ScreenScaffold(title: "Detection") {
            VStack(alignment: .leading, spacing: Spacing.xxl) {
                // The two switches belong together: one glass group, divided by a hairline.
                GlassCard(padding: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        switchRow(
                            "Protection",
                            detail: "Watches for a fall or an unusual heart rate and starts a countdown before alerting your circle.",
                            isOn: Binding(get: { settings.isProtectionOn }, set: { model.setProtection($0) }))
                        Hairline()
                        VStack(alignment: .leading, spacing: 0) {
                            switchRow(
                                "Fall detection",
                                detail: fallDetail,
                                isOn: Binding(get: { settings.isFallDetectionOn },
                                              set: { on in model.update { $0.settings.isFallDetectionOn = on } }))
                                .disabled(!settings.isProtectionOn)
                            if let motionProblem, settings.isProtectionOn, settings.isFallDetectionOn {
                                motionNote(motionProblem)
                            }
                        }
                    }
                }
                .staggerReveal(index: 0)

                countdownCard
                    .staggerReveal(index: 1)
            }
            .animation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion), value: settings)
        }
        .eclipse(.ambient)
    }

    /// What fall detection does, said truthfully: it reads motion only while the app is open, and it claims to
    /// be detecting only when it can (the note under it says why it can't).
    private var fallDetail: String {
        guard settings.isProtectionOn else { return "Works while protection is on." }
        return settings.isFallDetectionOn && motionProblem == nil
            ? "Falls are detected while RescueMate is open."
            : "Notices a hard fall while RescueMate is open."
    }

    private func switchRow(_ title: String, detail: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(title)
                    .textStyle(.headline)
                    .foregroundStyle(Color.rm.textPrimary)
                Text(detail)
                    .textStyle(.footnote)
                    .foregroundStyle(Color.rm.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
            }
        }
        .tint(Color.rm.pinkAction)
        .padding(.horizontal, Spacing.xl)
        .padding(.vertical, Spacing.l)
    }

    /// Why fall detection can't run even though it's switched on, if it can't.
    private var motionProblem: (text: String, canFix: Bool)? {
        guard model.env.motion.isAvailable else {
            return ("Motion sensing isn't available on this iPhone, so a fall can't be noticed.", false)
        }
        switch model.permissions[.motion] {
        case .denied: return ("Motion & Fitness is off for RescueMate, so a fall can't be noticed.", true)
        case .unavailable: return ("This version can't read motion yet, so a fall can't be noticed.", false)
        default: return nil
        }
    }

    private func motionNote(_ problem: (text: String, canFix: Bool)) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.rm.amber)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(problem.text)
                    .textStyle(.footnote)
                    .foregroundStyle(Color.rm.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if problem.canFix {
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                    .textStyle(.headline)
                    .foregroundStyle(Color.rm.amber)
                    .frame(minHeight: Metrics.minHitTarget)
                }
            }
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.bottom, Spacing.l)
        .transition(.opacity)
    }

    private var countdownCard: some View {
        GlassCard(padding: Spacing.xl) {
            VStack(alignment: .leading, spacing: Spacing.l) {
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Text("Countdown")
                        .textStyle(.headline)
                        .foregroundStyle(Color.rm.textPrimary)
                    Text("How long you have to say you're OK after a fall or an unusual heart rate. A held SOS always counts down 10 seconds, because you've already asked for help.")
                        .textStyle(.footnote)
                        .foregroundStyle(Color.rm.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // Three options side by side; at accessibility sizes they stack so no number is squeezed.
                let isStacked = dynamicTypeSize.isAccessibilitySize
                let options = isStacked
                    ? AnyLayout(VStackLayout(spacing: Spacing.xs))
                    : AnyLayout(HStackLayout(spacing: Spacing.s))
                options {
                    ForEach(Self.countdowns, id: \.self) { seconds in
                        countdownOption(seconds)
                    }
                }
                .padding(Spacing.xs)
                .background(
                    Color.rm.neutralSoft,
                    in: isStacked
                        ? AnyShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                        : AnyShape(Capsule(style: .continuous))
                )
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Countdown length")
            }
        }
    }

    private func countdownOption(_ seconds: Int) -> some View {
        let isSelected = settings.countdownSeconds == seconds
        return Button {
            guard !isSelected else { return }
            Haptics.shared.selection()
            withAnimation(Motion.resolved(Motion.press, reduceMotion: reduceMotion)) {
                model.update { $0.settings.countdownSeconds = seconds }
            }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.xs) {
                Text("\(seconds)")
                    .textStyle(.sectionTitle)
                    .monospacedDigit()
                Text("sec")
                    .textStyle(.telemetry)
            }
            .foregroundStyle(isSelected ? Color.rm.textPrimary : Color.rm.textSecondary)
            .frame(maxWidth: .infinity, minHeight: Metrics.buttonHeight)
            .background {
                if isSelected {
                    Capsule()
                        .fill(Color.rm.pinkSoft)
                        .overlay(Capsule().strokeBorder(Color.rm.pink, lineWidth: Stroke.focus))
                        .matchedGeometryEffect(id: "selection", in: countdownSelection)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(seconds) seconds")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

#Preview {
    NavigationStack { DetectionView() }.previewApp(.you)
}
