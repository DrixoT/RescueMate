import SwiftUI

// MARK: - Color Tokens (DESIGN.md §2)

extension Color {
    /// Namespaced color tokens for RescueMate.
    static let rm = RescueMateColors.self
}

enum RescueMateColors {
    // Surfaces & hairlines
    /// `#000000` — App background. Nothing else is the background.
    static let void = Color(red: 0.0, green: 0.0, blue: 0.0)

    /// `#0C060C` — Tint of raised surfaces (used at 55–72% over the Eclipse).
    static let ink = Color(red: 12.0 / 255.0, green: 6.0 / 255.0, blue: 12.0 / 255.0)

    /// White 8% — Hairlines, card borders.
    static let line = Color.white.opacity(0.08)

    /// White 16% — Focused field border, selected row.
    static let lineStrong = Color.white.opacity(0.16)

    // Brand & emergency
    /// `#FF005C` — Brand and emergency color: corona, the one primary action, emergency states.
    static let pink = Color(red: 1.0, green: 0.0, blue: 92.0 / 255.0)

    /// `#FF4B8B` — Pressed and highlighted pink, gradient partner.
    static let pinkHot = Color(red: 1.0, green: 75.0 / 255.0, blue: 139.0 / 255.0)

    /// `#E60053` — The filled primary button. A step deeper than `pink` so its white label reaches 4.68:1.
    static let pinkAction = Color(red: 230.0 / 255.0, green: 0.0, blue: 83.0 / 255.0)

    /// `#C70048` — Gradient partner and pressed fill of the primary button (white label 5.97:1).
    static let pinkActionDeep = Color(red: 199.0 / 255.0, green: 0.0, blue: 72.0 / 255.0)

    /// `#FF9EC7` — White-hot rim; countdown numerals in the last 10 s.
    static let ember = Color(red: 1.0, green: 158.0 / 255.0, blue: 199.0 / 255.0)

    /// Pink 16% — Selected pill background, pink-tinted chips.
    static let pinkSoft = pink.opacity(0.16)

    /// `#52056B` — Nebula only. Never a UI color.
    static let violet = Color(red: 82.0 / 255.0, green: 5.0 / 255.0, blue: 107.0 / 255.0)

    // Semantic
    /// `#00FF9D` — "Protected", connected, delivered, safe. Always paired with a word or icon.
    static let signal = Color(red: 0.0, green: 1.0, blue: 157.0 / 255.0)

    /// `#FFB020` — Needs attention: missing permission, sensor disconnected, offline.
    static let amber = Color(red: 1.0, green: 176.0 / 255.0, blue: 32.0 / 255.0)

    /// `#00F3FF` — The assistant's voice (speaking indicator, its transcript label). Nothing else.
    static let ice = Color(red: 0.0, green: 243.0 / 255.0, blue: 1.0)

    // Type
    /// `#FFFFFF` — Titles, values, body.
    static let textPrimary = Color.white

    /// `#B0B0B0` — Supporting text (9.6:1 on black).
    static let textSecondary = Color(red: 176.0 / 255.0, green: 176.0 / 255.0, blue: 176.0 / 255.0)

    /// `#8A858D` — Captions, placeholders, mono labels at rest (5.8:1 on black).
    static let textTertiary = Color(red: 138.0 / 255.0, green: 133.0 / 255.0, blue: 141.0 / 255.0)

    // Derived surface & state tints (from DESIGN.md §2, §4, §9)
    /// `ink` at 40% — The tint inside every glass surface.
    static let glassTint = ink.opacity(0.40)

    /// White 22% — The lit top-leading edge of a glass surface.
    static let edgeLight = Color.white.opacity(0.22)

    /// White 32% — Border boost when Increase Contrast is enabled.
    static let lineHighContrast = Color.white.opacity(0.32)

    /// Semantic soft backgrounds derived at the same 16% opacity as `pinkSoft`.
    static let signalSoft = signal.opacity(0.14)
    static let amberSoft = amber.opacity(0.14)
    static let iceSoft = ice.opacity(0.14)
    static let neutralSoft = Color.white.opacity(0.06)

    /// Scrim stops (pure `void` at tuned opacity) for legibility over the bright Eclipse rim.
    static let scrimStrong = void.opacity(0.84)
    static let scrimMedium = void.opacity(0.54)
    static let scrimSubtle = void.opacity(0.24)

    /// `pinkAction → pinkActionDeep`, the only gradient besides the corona. Both ends keep a white
    /// 17 pt semibold label above 4.5:1.
    static let primaryGradient = LinearGradient(
        colors: [pinkAction, pinkActionDeep],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    /// Pressed state fill for the primary button.
    static let primaryPressedGradient = LinearGradient(
        colors: [pinkActionDeep, pinkActionDeep],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

// MARK: - Spacing Tokens (DESIGN.md §4 — 4 pt grid)

nonisolated enum Spacing {
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 16
    static let xl: CGFloat = 20
    static let xxl: CGFloat = 24
    static let section: CGFloat = 32
    static let hero: CGFloat = 48

    /// Standard screen horizontal margin.
    static let gutter: CGFloat = xl
}

// MARK: - Radius Tokens (DESIGN.md §4)

nonisolated enum Radius {
    static let card: CGFloat = 22
    static let control: CGFloat = 14
    static let chip: CGFloat = 999

    /// Concentric inner radius (`outer - padding`), clamped at zero.
    static func concentric(outer: CGFloat, padding: CGFloat) -> CGFloat {
        max(0, outer - padding)
    }
}

// MARK: - Stroke Widths

nonisolated enum Stroke {
    /// 1 logical px hairline matching `DESIGN.md` §4 borders.
    static let hairline: CGFloat = 1
    /// Focused or increased-contrast border.
    static let focus: CGFloat = 1.5
    /// Wordmark ring and waveform stroke.
    static let ring: CGFloat = 2
    /// SOS progress arc stroke.
    static let progress: CGFloat = 3
    /// Subtle tick stroke.
    static let tick: CGFloat = 1.5
}

// MARK: - Component Metrics & Opacity Tokens

nonisolated enum Metrics {
    static let minHitTarget: CGFloat = 44
    static let buttonHeight: CGFloat = 56
    static let fieldHeight: CGFloat = 56
    static let sosMinDiameter: CGFloat = 200
    /// Assist's talk control at accessibility sizes, where it sits in the transcript instead of on the orb.
    static let assistInlineOrbSize: CGFloat = 88
    /// The square inscribed in the SOS disc, as a share of its diameter: the words stay inside it.
    static let sosInscribedRatio: CGFloat = 0.7
    /// Lowers a bitmap brand mark set inline with text to sit on the words' optical centre.
    static let inlineMarkBaselineOffset: CGFloat = -3
    static let sosDefaultDiameter: CGFloat = 224
    static let sosShieldSize: CGFloat = 52
    static let sosTickCount: Int = 60
    static let sosTickLength: CGFloat = 6
    static let sosTickActiveLength: CGFloat = 11
    static let sosTickInset: CGFloat = 16
    static let sosArcInset: CGFloat = 4
    static let sosHysteresisPadding: CGFloat = 44
    static let sliderTrackHeight: CGFloat = 60
    static let sliderThumbSize: CGFloat = 52
    static let sliderThumbInset: CGFloat = 4
    static let sliderCompleteThreshold: CGFloat = 0.82
    static let statusDotSize: CGFloat = 7
    static let statusDotPulseScale: CGFloat = 1.65
    static let wordmarkRingSize: CGFloat = 22
    static let wordmarkOrbitSize: CGFloat = 32
    static let avatarSize: CGFloat = 44
    static let heartTraceHeight: CGFloat = 42
    static let heartTraceCompactHeight: CGFloat = 26
    static let heartTraceDotSize: CGFloat = 5
    static let iconSmall: CGFloat = 14
    static let iconMedium: CGFloat = 18
    static let iconLarge: CGFloat = 22
    static let swatchHeight: CGFloat = 48
    static let countdownUrgentThreshold: Int = 10

    /// Glass edge: glow blur, glow strength, and how strongly a state tint rings the edge.
    static let glassGlowRadius: CGFloat = 4
    static let glassGlowOpacity: Double = 0.6
    static let edgeTintOpacity: Double = 0.5
    static let edgeTintLeadOpacity: Double = 0.85

    static let disabledOpacity: Double = 0.42
    static let pressedOpacity: Double = 0.84
    static let tickIdleOpacity: Double = 0.22
    static let tickActiveOpacity: Double = 0.96
    static let traceBaselineOpacity: Double = 0.14
    static let traceAreaOpacity: Double = 0.16
    static let wordmarkOrbitOpacity: Double = 0.42
    static let wordmarkInnerGlowOpacity: Double = 0.35
    static let sliderChevronsRestOpacity: Double = 0.48
    /// How far a radial scrim extends past its content, so it fades out instead of ending at the content's edge.
    static let scrimBleed: CGFloat = 28
    /// The least the wordmark may shrink to stay on one line.
    static let wordmarkMinimumScale: CGFloat = 0.8
    /// The soft fade at the foot of a scroll viewport (above a pinned bar or the tab bar).
    static let viewportFade: CGFloat = 16
    static let scrimEdgeHeight: CGFloat = 140
    static let incomingMapHeight: CGFloat = 240
    /// The incoming alert's map once a Medical ID shares the screen with it.
    static let incomingMapCompactHeight: CGFloat = 112
    /// Live location's map, as a share of the visible height.
    static let liveLocationMapShare: CGFloat = 0.4
}

// MARK: - Glass Surface (DESIGN.md §4)

/// The one raised surface: iOS 26 Liquid Glass tinted with `ink`, with a lit edge instead of a border.
/// Under Reduce Transparency it becomes opaque `ink` with a `lineStrong` border; Increase Contrast adds a
/// strong border either way.
struct GlassSurfaceModifier<S: InsettableShape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    let shape: S
    /// A state colour (amber, pink) for the edge; nil for the neutral lit edge.
    let edgeTint: Color?
    let interactive: Bool

    private var isHighContrast: Bool { contrast == .increased }

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(shape.fill(Color.rm.ink))
                .overlay {
                    shape
                        .strokeBorder(
                            isHighContrast ? Color.rm.lineHighContrast : (edgeTint ?? Color.rm.lineStrong),
                            lineWidth: isHighContrast ? Stroke.focus : Stroke.hairline
                        )
                        .allowsHitTesting(false)
                }
        } else {
            content
                .glassEffect(glass, in: shape)
                .overlay { edge.allowsHitTesting(false) }
        }
    }

    private var glass: Glass {
        let tinted = Glass.regular.tint(Color.rm.glassTint)
        return interactive ? tinted.interactive() : tinted
    }

    /// Light from the top-leading corner, fading by the middle; a state tint rings the whole edge.
    private var edgeGradient: LinearGradient {
        let light = Color.rm.edgeLight
        let tail = edgeTint.map { $0.opacity(Metrics.edgeTintOpacity) } ?? .clear
        return LinearGradient(
            stops: [
                .init(color: edgeTint.map { $0.opacity(Metrics.edgeTintLeadOpacity) } ?? light, location: 0),
                .init(color: tail, location: 0.55),
                .init(color: tail, location: 1),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    private var edge: some View {
        ZStack {
            // The glow: the same light, softened. Light, not shadow.
            shape
                .strokeBorder(edgeGradient, lineWidth: Stroke.ring)
                .blur(radius: Metrics.glassGlowRadius)
                .opacity(Metrics.glassGlowOpacity)
            shape.strokeBorder(edgeGradient, lineWidth: Stroke.hairline)
            if isHighContrast {
                shape.strokeBorder(Color.rm.lineHighContrast, lineWidth: Stroke.focus)
            }
        }
    }
}

extension View {
    /// A rounded glass surface (`DESIGN.md` §4). `interactive` for things that are pressed.
    func glassSurface(
        cornerRadius: CGFloat = Radius.card,
        edgeTint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        modifier(GlassSurfaceModifier(
            shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
            edgeTint: edgeTint,
            interactive: interactive
        ))
    }

    /// A glass capsule: status pills, capsule buttons, the composer.
    func glassCapsule(edgeTint: Color? = nil, interactive: Bool = false) -> some View {
        modifier(GlassSurfaceModifier(
            shape: Capsule(style: .continuous),
            edgeTint: edgeTint,
            interactive: interactive
        ))
    }
}
