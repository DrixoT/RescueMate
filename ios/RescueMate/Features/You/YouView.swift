import RescueMateCore
import SwiftUI

enum YouRoute: Hashable {
    case medical, sensor, detection, history, account, about
}

/// You: the Medical ID first, then the sensor, detection, history, account and about.
struct YouView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScreenScaffold(title: "You") {
            VStack(alignment: .leading, spacing: Spacing.xxl) {
                NavigationLink(value: YouRoute.medical) { MedicalIDCard() }
                    .buttonStyle(PressableCardStyle())
                    .staggerReveal(index: 0)
                settings
                    .staggerReveal(index: 1)
            }
        }
        .navigationDestination(for: YouRoute.self) { route in
            Group {
                switch route {
                case .medical: MedicalDetailsView()
                case .sensor: SensorView()
                case .detection: DetectionView()
                case .history: HistoryView()
                case .account: AccountView()
                case .about: AboutView()
                }
            }
            .containerBackground(.clear, for: .navigation)
        }
        // Tab roots carry no navigation bar, so the title sits at the same height on Circle, Assist and You.
        .toolbar(.hidden, for: .navigationBar)
        .eclipse(.ambient)
    }

    private var settings: some View {
        GlassCard(padding: 0) {
            VStack(spacing: 0) {
                SettingsLink(.sensor, "Heart-rate sensor", detail: sensorDetail) { sensorBadge }
                Hairline()
                SettingsLink(.detection, "Detection", detail: detectionDetail)
                Hairline()
                SettingsLink(.history, "History", detail: historyDetail)
                Hairline()
                SettingsLink(.account, "Account", detail: accountDetail)
                Hairline()
                SettingsLink(.about, "About", detail: nil)
            }
        }
    }

    private var sensorDetail: String {
        switch model.sensor {
        case .none: "None paired"
        case .connecting(let s), .connected(let s), .lost(let s): s.name
        }
    }

    /// A paired sensor's state. Never having paired one is not a problem, so that shows no badge; one that
    /// dropped is, so it shows in amber.
    @ViewBuilder private var sensorBadge: some View {
        switch model.sensor {
        case .connected: InlineStatus("Connected", tone: .neutral)
        case .connecting: InlineStatus("Connecting", tone: .neutral, systemImage: "ellipsis")
        case .lost: InlineStatus("Disconnected", tone: .amber, systemImage: "exclamationmark.triangle.fill")
        case .none: EmptyView()
        }
    }

    private var detectionDetail: String {
        let settings = model.data.settings
        guard settings.isProtectionOn else { return "Protection is paused" }
        return "\(settings.isFallDetectionOn ? "Fall detection on while RescueMate is open" : "Fall detection off") · \(settings.countdownSeconds) s countdown"
    }

    private var historyDetail: String {
        switch model.data.history.count {
        case 0: "No emergencies yet"
        case 1: "1 emergency"
        case let n: "\(n) emergencies"
        }
    }

    private var accountDetail: String? {
        guard case .signedIn(let user) = model.session else { return nil }
        return user.email ?? user.name
    }
}

/// One row of a grouped card that pushes a detail screen: its name, its one-line state, a badge and a chevron.
/// At accessibility sizes the badge moves under the words so the title keeps the full width.
struct SettingsLink<Badge: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let route: YouRoute
    let title: String
    let detail: String?
    @ViewBuilder let badge: () -> Badge

    init(_ route: YouRoute, _ title: String, detail: String?,
         @ViewBuilder badge: @escaping () -> Badge = { EmptyView() }) {
        self.route = route
        self.title = title
        self.detail = detail
        self.badge = badge
    }

    var body: some View {
        let isStacked = dynamicTypeSize.isAccessibilitySize
        NavigationLink(value: route) {
            HStack(spacing: Spacing.m) {
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Text(title)
                        .textStyle(.headline)
                        .foregroundStyle(Color.rm.textPrimary)
                    if let detail {
                        Text(detail)
                            .textStyle(.callout)
                            .foregroundStyle(Color.rm.textSecondary)
                            .contentTransition(.numericText())
                    }
                    if isStacked {
                        badge().padding(.top, Spacing.xs)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if !isStacked { badge() }
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.rm.textTertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, Spacing.xl)
            .padding(.vertical, Spacing.l)
            .frame(maxWidth: .infinity, minHeight: Metrics.buttonHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableCardStyle())
    }
}

/// A status word on a flat capsule, for a status that sits inside a glass group or card: a glass pill there
/// would be glass on glass. A live state gets the breathing dot, a still one its symbol; the word always says it.
struct InlineStatus: View {
    let label: String
    let tone: StatusTone
    let systemImage: String?

    /// `systemImage` nil means a live state, marked with the breathing dot.
    init(_ label: String, tone: StatusTone, systemImage: String? = nil) {
        self.label = label
        self.tone = tone
        self.systemImage = systemImage
    }

    var body: some View {
        HStack(spacing: Spacing.s) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(tone.foreground)
                    .accessibilityHidden(true)
            } else {
                LiveDot(color: tone.foreground)
            }
            Text(label)
                .textStyle(.telemetry)
                .foregroundStyle(tone == .neutral ? Color.rm.textSecondary : tone.foreground)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s)
        .background(Capsule(style: .continuous).fill(tone.softBackground))
        .overlay(
            Capsule(style: .continuous).strokeBorder(
                tone == .neutral ? Color.rm.line : tone.foreground.opacity(Metrics.edgeTintOpacity),
                lineWidth: Stroke.hairline
            )
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }
}

/// A 1 px `line` divider inside a grouped card.
struct Hairline: View {
    var body: some View {
        Rectangle().fill(Color.rm.line).frame(height: Stroke.hairline).accessibilityHidden(true)
    }
}

#Preview("You") {
    NavigationStack { YouView() }.previewApp(.you)
}
