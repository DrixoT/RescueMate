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
                SettingsLink(.sensor, "Heart-rate sensor", systemImage: "heart", detail: sensorDetail) {
                    sensorBadge
                }
                Hairline()
                SettingsLink(.detection, "Detection", systemImage: "figure.fall", detail: detectionDetail)
                Hairline()
                SettingsLink(.history, "History", systemImage: "clock.arrow.circlepath", detail: historyDetail)
                Hairline()
                SettingsLink(.account, "Account", systemImage: "person", detail: accountDetail)
                Hairline()
                SettingsLink(.about, "About", systemImage: "info.circle", detail: nil)
            }
        }
    }

    private var sensorDetail: String {
        switch model.sensor {
        case .none: "None paired"
        case .connecting(let s), .connected(let s), .lost(let s): s.name
        }
    }

    @ViewBuilder private var sensorBadge: some View {
        switch model.sensor {
        case .connected: TelemetryLabel("Connected", color: Color.rm.signal, systemImage: "circle.fill")
        case .connecting: TelemetryLabel("Connecting", systemImage: "ellipsis")
        case .lost: TelemetryLabel("Disconnected", color: Color.rm.amber, systemImage: "exclamationmark.triangle.fill")
        case .none: EmptyView()
        }
    }

    private var detectionDetail: String {
        let settings = model.data.settings
        guard settings.isProtectionOn else { return "Protection is paused" }
        return "\(settings.isFallDetectionOn ? "Fall detection on" : "Fall detection off") · \(settings.countdownSeconds) s countdown"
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

/// One row of a grouped card that pushes a detail screen.
struct SettingsLink<Badge: View>: View {
    let route: YouRoute
    let title: String
    let systemImage: String
    let detail: String?
    @ViewBuilder let badge: () -> Badge

    init(_ route: YouRoute, _ title: String, systemImage: String, detail: String?,
         @ViewBuilder badge: @escaping () -> Badge = { EmptyView() }) {
        self.route = route
        self.title = title
        self.systemImage = systemImage
        self.detail = detail
        self.badge = badge
    }

    var body: some View {
        NavigationLink(value: route) {
            HStack(spacing: Spacing.m) { content }
            .padding(.horizontal, Spacing.l)
            .padding(.vertical, Spacing.m)
            .frame(maxWidth: .infinity, minHeight: Metrics.buttonHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableCardStyle())
    }

    @ViewBuilder private var content: some View {
        HStack(spacing: Spacing.m) {
            Image(systemName: systemImage)
                .font(.body.weight(.medium))
                .foregroundStyle(Color.rm.textSecondary)
                .frame(width: Metrics.iconLarge)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(title)
                    .textStyle(.headline)
                    .foregroundStyle(Color.rm.textPrimary)
                if let detail {
                    Text(detail)
                        .textStyle(.footnote)
                        .foregroundStyle(Color.rm.textSecondary)
                        .contentTransition(.numericText())
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 0)
        HStack(spacing: Spacing.s) {
            badge()
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color.rm.textTertiary)
                .accessibilityHidden(true)
        }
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
