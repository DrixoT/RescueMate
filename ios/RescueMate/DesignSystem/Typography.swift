import SwiftUI

// MARK: - Text Styles (DESIGN.md §3)

/// Every typographic role defined by `DESIGN.md` §3.
enum RMTextStyle: Sendable {
    /// Orbitron 700, 17 pt, tracking +3, fixed.
    case wordmark
    /// SF Pro Expanded heavy, 112 pt, monospaced digits, fixed size.
    case countdown
    /// SF Pro Expanded bold, 44 pt, monospaced digits, scales with `.largeTitle`.
    case heroNumber
    /// SF Pro Expanded semibold, 28 pt, tracking −0.4, scales with `.title`.
    case screenTitle
    /// SF Pro semibold, 20 pt, scales with `.title3`.
    case sectionTitle
    /// SF Pro semibold, 17 pt, scales with `.headline`.
    case headline
    /// SF Pro regular, 17 pt, scales with `.body`.
    case body
    /// SF Pro regular, 16 pt, scales with `.callout`.
    case callout
    /// SF Pro regular, 13 pt, scales with `.footnote`.
    case footnote
    /// SF Mono medium, 11 pt, uppercase, tracking +2.2, scales with `.caption2`.
    case telemetry
    /// SF Mono medium, 13 pt, uppercase, tracking +2.8, scales with `.footnote`.
    case telemetryLarge

    static let orbitronFamilyName = "Orbitron"

    var baseSize: CGFloat {
        switch self {
        case .wordmark: 17
        case .countdown: 112
        case .heroNumber: 44
        case .screenTitle: 28
        case .sectionTitle: 20
        case .headline: 17
        case .body: 17
        case .callout: 16
        case .footnote: 13
        case .telemetry: 11
        case .telemetryLarge: 13
        }
    }

    var relativeTextStyle: Font.TextStyle {
        switch self {
        case .wordmark: .headline
        case .countdown: .largeTitle
        case .heroNumber: .largeTitle
        case .screenTitle: .title
        case .sectionTitle: .title3
        case .headline: .headline
        case .body: .body
        case .callout: .callout
        case .footnote: .footnote
        case .telemetry: .caption2
        case .telemetryLarge: .footnote
        }
    }

    var scalesWithDynamicType: Bool {
        switch self {
        case .wordmark, .countdown:
            false
        default:
            true
        }
    }

    var tracking: CGFloat {
        switch self {
        case .wordmark: 3.0
        case .screenTitle: -0.4
        case .telemetry: 2.2
        case .telemetryLarge: 2.8
        default: 0.0
        }
    }

    var isUppercased: Bool {
        switch self {
        case .telemetry, .telemetryLarge:
            true
        default:
            false
        }
    }

    var lineSpacing: CGFloat {
        switch self {
        case .body, .callout: 3
        case .footnote: 2
        default: 0
        }
    }
}

// MARK: - View Modifier

struct RMTextStyleModifier: ViewModifier {
    @Environment(\.legibilityWeight) private var legibilityWeight
    @ScaledMetric private var scaledSize: CGFloat

    let style: RMTextStyle

    init(style: RMTextStyle) {
        self.style = style
        self._scaledSize = ScaledMetric(
            wrappedValue: style.baseSize,
            relativeTo: style.relativeTextStyle
        )
    }

    private var effectiveSize: CGFloat {
        guard style.scalesWithDynamicType else { return style.baseSize }
        // Telemetry is tracked, uppercase and short: past AX1 a single word breaks mid-word, so like a status
        // pill it stops growing there.
        if style.isUppercased {
            return min(scaledSize, UIFontMetrics(forTextStyle: style.relativeTextStyle.uiKit)
                .scaledValue(for: style.baseSize, compatibleWith: Self.telemetryCap))
        }
        return scaledSize
    }

    private static let telemetryCap = UITraitCollection(preferredContentSizeCategory: .accessibilityMedium)

    private var resolvedFont: Font {
        let isBoldText = legibilityWeight == .bold
        switch style {
        case .wordmark:
            return Font.custom(RMTextStyle.orbitronFamilyName, fixedSize: style.baseSize)
                .weight(isBoldText ? .heavy : .bold)

        case .countdown:
            // SF Pro, like every other number: the countdown is the one value that must never misread.
            return Font.system(size: style.baseSize, weight: isBoldText ? .black : .heavy)
                .width(.expanded)
                .monospacedDigit()

        case .heroNumber:
            // SF Pro, not Orbitron: a heart rate or blood type has to read at a glance, and
            // Orbitron's 7, 1 and O do not.
            return Font.system(size: effectiveSize, weight: isBoldText ? .heavy : .bold)
                .width(.expanded)
                .monospacedDigit()

        case .screenTitle:
            return Font.system(size: effectiveSize, weight: isBoldText ? .bold : .semibold)
                .width(.expanded)

        case .sectionTitle:
            return Font.system(size: effectiveSize, weight: isBoldText ? .bold : .semibold)

        case .headline:
            return Font.system(size: effectiveSize, weight: isBoldText ? .bold : .semibold)

        case .body:
            return Font.system(size: effectiveSize, weight: isBoldText ? .medium : .regular)

        case .callout:
            return Font.system(size: effectiveSize, weight: isBoldText ? .medium : .regular)

        case .footnote:
            return Font.system(size: effectiveSize, weight: isBoldText ? .medium : .regular)

        case .telemetry:
            return Font.system(
                size: effectiveSize,
                weight: isBoldText ? .semibold : .medium,
                design: .monospaced
            )

        case .telemetryLarge:
            return Font.system(
                size: effectiveSize,
                weight: isBoldText ? .semibold : .medium,
                design: .monospaced
            )
        }
    }

    func body(content: Content) -> some View {
        content
            .font(resolvedFont)
            .tracking(style.tracking)
            .lineSpacing(style.lineSpacing)
            .textCase(style.isUppercased ? .uppercase : nil)
    }
}

extension View {
    /// Applies a single `DESIGN.md` §3 text style with Dynamic Type scaling, tracking, and casing.
    func textStyle(_ style: RMTextStyle) -> some View {
        modifier(RMTextStyleModifier(style: style))
    }
}

private extension Font.TextStyle {
    /// The UIKit style the same Dynamic Type curve belongs to.
    var uiKit: UIFont.TextStyle {
        switch self {
        case .largeTitle: .largeTitle
        case .title: .title1
        case .title2: .title2
        case .title3: .title3
        case .headline: .headline
        case .subheadline: .subheadline
        case .callout: .callout
        case .footnote: .footnote
        case .caption: .caption1
        case .caption2: .caption2
        default: .body
        }
    }
}
