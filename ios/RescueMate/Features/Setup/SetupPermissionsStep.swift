import SwiftUI
import UIKit

/// Setup step 4: explicit, tap-to-request permissions with one-sentence rationales, a small status line
/// under each title, and direct Settings guidance when denied. Green appears only on "Allowed".
struct SetupPermissionsStep: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @Binding var statuses: [Permission: PermissionStatus]
    @State private var requesting: Permission?

    private let items = SetupPermissionItem.all

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xl) {
            VStack(alignment: .leading, spacing: Spacing.s) {
                Text("Permissions")
                    .textStyle(.screenTitle)
                    .foregroundStyle(Color.rm.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)

                Text("Nothing is requested until you tap Allow. You can change any of these later in Settings.")
                    .textStyle(.callout)
                    .foregroundStyle(Color.rm.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // The five belong together, so they share one glass group with hairline dividers. A denied
            // permission rings the group's edge in amber; its row says which one and how to fix it.
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.permission) { index, item in
                    if index > 0 {
                        Rectangle()
                            .fill(Color.rm.line)
                            .frame(height: Stroke.hairline)
                            .padding(.leading, Spacing.l + Metrics.avatarSize + Spacing.m)
                            .accessibilityHidden(true)
                    }
                    permissionRow(item)
                        .staggerReveal(index: index)
                }
            }
            .glassSurface(cornerRadius: Radius.card, edgeTint: hasDenied ? Color.rm.amber : nil)
        }
    }

    private func currentStatus(of permission: Permission) -> PermissionStatus {
        statuses[permission] ?? model.permissions[permission] ?? .notDetermined
    }

    private var hasDenied: Bool {
        items.contains { currentStatus(of: $0.permission) == .denied }
    }

    private func permissionRow(_ item: SetupPermissionItem) -> some View {
        let status = currentStatus(of: item.permission)
        let isRequesting = requesting == item.permission

        return VStack(alignment: .leading, spacing: Spacing.m) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: Spacing.m) {
                    HStack(alignment: .top, spacing: Spacing.m) {
                        iconBadge(for: item, status: status)
                        titleAndReason(for: item, status: status)
                    }
                    actionControl(for: item, status: status, isRequesting: isRequesting)
                }
            } else {
                HStack(alignment: .top, spacing: Spacing.m) {
                    iconBadge(for: item, status: status)
                    titleAndReason(for: item, status: status)
                    actionControl(for: item, status: status, isRequesting: isRequesting)
                }
            }

            if status == .denied {
                Text(item.settingsGuidance)
                    .textStyle(.footnote)
                    .foregroundStyle(Color.rm.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Spacing.l)
        .accessibilityElement(children: .contain)
    }

    /// The permission's symbol is quiet in every state; its status line carries the colour.
    private func iconBadge(for item: SetupPermissionItem, status: PermissionStatus) -> some View {
        ZStack {
            Circle().fill(Color.rm.ink)
            Circle().strokeBorder(Color.rm.line, lineWidth: Stroke.hairline)
            Image(systemName: item.systemImage)
                .font(.callout.weight(.semibold))
                .foregroundStyle(Color.rm.textSecondary)
        }
        .frame(width: Metrics.avatarSize, height: Metrics.avatarSize)
        .accessibilityHidden(true)
    }

    private func titleAndReason(for item: SetupPermissionItem, status: PermissionStatus) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text(item.title)
                .textStyle(.headline)
                .foregroundStyle(Color.rm.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            switch status {
            case .granted:
                TelemetryLabel("Allowed", color: Color.rm.textSecondary, systemImage: "checkmark.circle.fill")
            case .denied:
                TelemetryLabel("Not allowed", color: Color.rm.amber, systemImage: "exclamationmark.triangle.fill")
            case .unavailable:
                TelemetryLabel("Not on this device", color: Color.rm.textTertiary, systemImage: "minus.circle")
            case .notDetermined:
                EmptyView()
            }

            Text(item.reason)
                .textStyle(.footnote)
                .foregroundStyle(Color.rm.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func actionControl(
        for item: SetupPermissionItem,
        status: PermissionStatus,
        isRequesting: Bool
    ) -> some View {
        switch status {
        case .granted, .unavailable:
            // The status line under the title says it; the copy keeps the card's full width.
            EmptyView()

        case .notDetermined:
            Button {
                Task { await request(item.permission) }
            } label: {
                ZStack {
                    Text("Allow")
                        .textStyle(.telemetry)
                        .foregroundStyle(Color.rm.textPrimary)
                        .opacity(isRequesting ? 0 : 1)

                    if isRequesting {
                        ProgressView()
                            .tint(Color.rm.textPrimary)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, Spacing.l)
                .frame(minWidth: Metrics.minHitTarget, minHeight: Metrics.minHitTarget)
                .background(Capsule(style: .continuous).fill(Color.rm.neutralSoft))
                .overlay {
                    Capsule(style: .continuous)
                        .strokeBorder(
                            contrast == .increased ? Color.rm.lineHighContrast : Color.rm.lineStrong,
                            lineWidth: contrast == .increased ? Stroke.focus : Stroke.hairline
                        )
                }
            }
            .buttonStyle(.plain)
            .disabled(requesting != nil)
            .accessibilityLabel("Allow \(item.title)")
            .accessibilityValue(isRequesting ? "Requesting" : "Not allowed")

        case .denied:
            Button {
                Haptics.shared.selection()
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    openURL(url)
                }
            } label: {
                HStack(spacing: Spacing.xs) {
                    Text("Settings")
                        .textStyle(.telemetry)
                        .foregroundStyle(Color.rm.amber)
                    Image(systemName: "arrow.up.forward")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Color.rm.amber)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, Spacing.m)
                .frame(minWidth: Metrics.minHitTarget, minHeight: Metrics.minHitTarget)
                .background(Capsule(style: .continuous).fill(Color.rm.amberSoft))
                .overlay {
                    Capsule(style: .continuous)
                        .strokeBorder(
                            contrast == .increased
                                ? Color.rm.amber
                                : Color.rm.amber.opacity(Metrics.wordmarkInnerGlowOpacity),
                            lineWidth: Stroke.hairline
                        )
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open Settings for \(item.title)")
            .accessibilityHint(item.settingsGuidance)
        }
    }

    private func request(_ permission: Permission) async {
        guard requesting == nil else { return }
        Haptics.shared.selection()
        requesting = permission
        let result = await model.env.permissions.request(permission)
        withAnimation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion)) {
            statuses[permission] = result
        }
        if result == .granted {
            Haptics.shared.contactReached()
        } else if result == .denied {
            Haptics.shared.error()
        }
        requesting = nil
        await model.sceneBecameActive()
    }
}

// MARK: - Permission Metadata

struct SetupPermissionItem: Identifiable {
    let permission: Permission
    let title: String
    let systemImage: String
    let reason: String
    let settingsGuidance: String

    var id: Permission { permission }

    static let all: [SetupPermissionItem] = [
        SetupPermissionItem(
            permission: .location,
            title: "Location",
            systemImage: "location.fill",
            reason: "Sends your position to your circle when an alert goes out.",
            settingsGuidance: "Turn on Location in Settings › RescueMate › Location."
        ),
        SetupPermissionItem(
            permission: .notifications,
            title: "Notifications",
            systemImage: "bell.fill",
            reason: "Warns you before alerting your circle and delivers incoming alerts.",
            settingsGuidance: "Turn on Notifications in Settings › RescueMate › Notifications."
        ),
        SetupPermissionItem(
            permission: .motion,
            title: "Motion",
            systemImage: "figure.fall",
            reason: "Notices a hard fall while RescueMate is open.",
            settingsGuidance: "Turn on Motion & Fitness in Settings › RescueMate."
        ),
        SetupPermissionItem(
            permission: .microphone,
            title: "Microphone",
            systemImage: "mic.fill",
            reason: "Lets you speak to the assistant hands-free.",
            settingsGuidance: "Turn on Microphone in Settings › RescueMate."
        ),
        SetupPermissionItem(
            permission: .bluetooth,
            title: "Bluetooth",
            systemImage: "dot.radiowaves.left.and.right",
            reason: "Connects to a heart-rate sensor to watch for unusual rates.",
            settingsGuidance: "Turn on Bluetooth in Settings › RescueMate."
        ),
    ]
}
