import SwiftUI

/// Live delivery status for a circle member during an active alert (DESIGN.md §6).
enum ContactAlertStatus: String, CaseIterable, Sendable {
    case queued
    case calling
    /// They pressed 1 on the alert call or replied to the text (the server writes nothing less as this).
    case responded
    case texted
    case failed

    var label: String {
        switch self {
        case .queued: "Queued"
        case .calling: "Calling"
        case .responded: "Responded"
        case .texted: "Texted"
        case .failed: "Failed"
        }
    }

    var systemImage: String {
        switch self {
        case .queued: "clock"
        case .calling: "phone.arrow.up.right.fill"
        case .responded: "hand.raised.fill"
        case .texted: "message.fill"
        case .failed: "exclamationmark.triangle.fill"
        }
    }

    var color: Color {
        switch self {
        case .queued: Color.rm.textTertiary
        case .calling: Color.rm.pink
        // Delivered is good news but not "safe": white with its symbol. Green is only safe or protected.
        case .responded: Color.rm.textPrimary
        case .texted: Color.rm.textPrimary
        case .failed: Color.rm.amber
        }
    }

    var softBackground: Color {
        switch self {
        case .queued: Color.rm.neutralSoft
        case .calling: Color.rm.pinkSoft
        case .responded: Color.rm.neutralSoft
        case .texted: Color.rm.neutralSoft
        case .failed: Color.rm.amberSoft
        }
    }

    var isLive: Bool {
        self == .calling
    }
}

/// Circle contact row with initials avatar, name, relationship, and optional live alert status.
/// Reflows cleanly through AX5 without truncating names or statuses.
struct ContactRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    let name: String
    let relationship: String
    var status: ContactAlertStatus? = nil
    var statusDetail: String? = nil
    var isEmbedded: Bool = false
    var isLoading: Bool = false
    var isDisabled: Bool = false
    var action: (() -> Void)? = nil

    private var initials: String {
        let parts = name
            .split(whereSeparator: { $0.isWhitespace })
            .prefix(2)
        let letters = parts.compactMap { $0.first }.map(String.init).joined()
        return letters.isEmpty ? "?" : letters.uppercased()
    }

    var body: some View {
        Group {
            if let action {
                Button(action: action) {
                    container
                }
                .buttonStyle(ContactRowButtonStyle())
                .disabled(isDisabled || isLoading)
            } else {
                container
                    .opacity(isDisabled ? Metrics.disabledOpacity : 1.0)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary)
        .accessibilityAddTraits(action == nil ? [] : .isButton)
    }

    @ViewBuilder
    private var container: some View {
        if isEmbedded {
            rowLayout
                .padding(.vertical, Spacing.m)
                .frame(minHeight: Metrics.minHitTarget)
        } else {
            // Only a failure rings the edge (DESIGN.md §4); the status capsule already says calling.
            GlassCard(
                padding: Spacing.l,
                edgeTint: status == .failed ? Color.rm.amber : nil
            ) {
                rowLayout
            }
        }
    }

    @ViewBuilder
    private var rowLayout: some View {
        if dynamicTypeSize.isAccessibilitySize {
            // No avatar and no pill: at these sizes they crowd the name and push the status out of sight,
            // so the status joins the second line and a row stays two lines.
            VStack(alignment: .leading, spacing: Spacing.m) {
                identityBlock
                if isLoading {
                    ProgressView()
                        .tint(Color.rm.textSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(spacing: Spacing.m) {
                avatar
                // Before the spacer, or the two split the width and a longer second line wraps early.
                identityBlock.layoutPriority(1)
                Spacer(minLength: Spacing.s)
                if isLoading {
                    ProgressView()
                        .tint(Color.rm.textSecondary)
                } else if let status {
                    statusBadge(for: status)
                } else if action != nil {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.rm.textTertiary)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    /// A quiet, glass-free circle: it sits on the row's glass, never glass on glass.
    private var avatar: some View {
        ZStack {
            Circle()
                .fill(Color.rm.neutralSoft)
            Circle()
                .strokeBorder(
                    contrast == .increased ? Color.rm.lineHighContrast : Color.rm.lineStrong,
                    lineWidth: Stroke.hairline
                )
            Text(initials)
                .textStyle(.headline)
                .foregroundStyle(Color.rm.textPrimary)
                .minimumScaleFactor(0.75)
        }
        .frame(width: Metrics.avatarSize, height: Metrics.avatarSize)
        .accessibilityHidden(true)
    }

    private var identityBlock: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text(name)
                .textStyle(.headline)
                .foregroundStyle(Color.rm.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            relationshipLine
            if let statusDetail, !statusDetail.isEmpty {
                Text(statusDetail)
                    .textStyle(.footnote)
                    .foregroundStyle(status == .failed ? Color.rm.amber : Color.rm.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// "Sister", or at accessibility sizes during an alert "Sister · Responded" with the status's symbol.
    @ViewBuilder
    private var relationshipLine: some View {
        if dynamicTypeSize.isAccessibilitySize, !isLoading, let status {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.xs) {
                Image(systemName: status.systemImage)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(status.color)
                    .accessibilityHidden(true)
                let word = Text(status.label)
                    .foregroundStyle(status == .queued ? Color.rm.textSecondary : status.color)
                Text("\(relationship) · \(word)")
                    .textStyle(.footnote)
                    .foregroundStyle(Color.rm.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            Text(relationship)
                .textStyle(.footnote)
                .foregroundStyle(Color.rm.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// A small flat capsule (it sits on the row's glass): the live dot while calling, else the status's
    /// symbol, and the telemetry word, tinted by the state.
    private func statusBadge(for status: ContactAlertStatus) -> some View {
        HStack(spacing: Spacing.xs) {
            if status.isLive {
                LiveDot(color: status.color)
            } else {
                Image(systemName: status.systemImage)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(status.color)
                    .contentTransition(.symbolEffect(.replace))
                    .accessibilityHidden(true)
            }
            // One word at a time: the old one leaves at once and the new one fades in, so a change from
            // QUEUED to TEXTED never shows both superimposed while the capsule springs to its new width.
            Text(status.label)
                .textStyle(.telemetry)
                .foregroundStyle(status == .queued ? Color.rm.textSecondary : status.color)
                .id(status)
                .transition(.asymmetric(insertion: .opacity, removal: .identity))
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.xs)
        .background(Capsule(style: .continuous).fill(status.softBackground))
        .overlay {
            // The fill alone carries the state; Increase Contrast adds an edge in the state's colour.
            if contrast == .increased {
                Capsule(style: .continuous)
                    .strokeBorder(status.color, lineWidth: Stroke.hairline)
            }
        }
        .animation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion), value: status)
    }

    private var accessibilitySummary: String {
        var parts = [name, relationship]
        if isLoading {
            parts.append("Loading")
        } else if let status {
            parts.append(status.label)
        }
        if let statusDetail, !statusDetail.isEmpty {
            parts.append(statusDetail)
        }
        return parts.joined(separator: ", ")
    }
}

private struct ContactRowButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let isPressed = configuration.isPressed && isEnabled
        configuration.label
            .scaleEffect(isPressed && !reduceMotion ? Motion.pressScale : 1.0)
            .opacity(isEnabled ? (isPressed ? Metrics.pressedOpacity : 1.0) : Metrics.disabledOpacity)
            .animation(Motion.resolved(Motion.press, reduceMotion: reduceMotion), value: isPressed)
    }
}

#Preview("ContactRow") {
    VStack(spacing: Spacing.m) {
        GlassCard {
            VStack(spacing: 0) {
                ContactRow(name: "Maya Patel", relationship: "Sister", status: .calling, isEmbedded: true)
                Divider().overlay(Color.rm.line)
                ContactRow(name: "David Chen", relationship: "Partner", status: .responded, isEmbedded: true)
                Divider().overlay(Color.rm.line)
                ContactRow(name: "Elena Morales", relationship: "Neighbor", status: .texted, isEmbedded: true)
                Divider().overlay(Color.rm.line)
                ContactRow(name: "Tomas Novak", relationship: "Friend", status: .queued, isEmbedded: true)
            }
        }
        ContactRow(name: "Nadia Okafor", relationship: "Colleague", status: .failed)
        ContactRow(name: "Samir Haddad", relationship: "Brother", action: {})
    }
    .padding(Spacing.gutter)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.rm.void)
    .preferredColorScheme(.dark)
}
