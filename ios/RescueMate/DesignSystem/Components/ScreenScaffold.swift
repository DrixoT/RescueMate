import SwiftUI

/// Standard scrolling screen layout over the live root `EclipseBackground` (DESIGN.md §4, §7).
/// Pairs a screen title in SF Pro Expanded with proper safe areas, a pure-black top scrim for
/// legibility, and an optional floating bottom action bar in iOS 26 Liquid Glass.
struct ScreenScaffold<HeaderAccessory: View, Content: View, BottomBar: View>: View {
    let title: String
    let eyebrow: String?
    let eyebrowColor: Color
    let showBottomBar: Bool
    @ViewBuilder let headerAccessory: () -> HeaderAccessory
    @ViewBuilder let content: () -> Content
    @ViewBuilder let bottomBar: () -> BottomBar

    init(
        title: String,
        eyebrow: String? = nil,
        eyebrowColor: Color = Color.rm.textTertiary,
        @ViewBuilder headerAccessory: @escaping () -> HeaderAccessory = { EmptyView() },
        @ViewBuilder content: @escaping () -> Content,
        @ViewBuilder bottomBar: @escaping () -> BottomBar
    ) {
        self.title = title
        self.eyebrow = eyebrow
        self.eyebrowColor = eyebrowColor
        self.showBottomBar = true
        self.headerAccessory = headerAccessory
        self.content = content
        self.bottomBar = bottomBar
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.xxl) {
                header
                content()
            }
            .padding(.horizontal, Spacing.gutter)
            .padding(.top, Spacing.l)
            .padding(.bottom, Spacing.section)
        }
        .scrollContentBackground(.hidden)
        .background(alignment: .top) {
            EclipseScrim(placement: .top)
                .frame(height: Metrics.scrimEdgeHeight)
                .ignoresSafeArea(edges: .top)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if showBottomBar {
                floatingBottomBar
            }
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: Spacing.m) {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                if let eyebrow {
                    TelemetryLabel(eyebrow, prefixed: true, color: eyebrowColor)
                }
                Text(title)
                    .textStyle(.screenTitle)
                    .foregroundStyle(Color.rm.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: Spacing.s)
            headerAccessory()
        }
    }

    private var floatingBottomBar: some View {
        // The action sits on a fade to black, not in a glass tray: scrolled content disappears
        // beneath it instead of smearing through, and the button is never glass on glass.
        VStack(spacing: Spacing.m) {
            bottomBar()
        }
        .padding(.horizontal, Spacing.gutter)
        .padding(.top, Spacing.xl)
        .padding(.bottom, Spacing.s)
        .frame(maxWidth: .infinity)
        .background(alignment: .bottom) {
            BottomFade()
                .ignoresSafeArea(edges: .bottom)
        }
    }
}

extension ScreenScaffold where BottomBar == EmptyView {
    init(
        title: String,
        eyebrow: String? = nil,
        eyebrowColor: Color = Color.rm.textTertiary,
        @ViewBuilder headerAccessory: @escaping () -> HeaderAccessory = { EmptyView() },
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.eyebrow = eyebrow
        self.eyebrowColor = eyebrowColor
        self.showBottomBar = false
        self.headerAccessory = headerAccessory
        self.content = content
        self.bottomBar = { EmptyView() }
    }
}

#Preview("ScreenScaffold") {
    let eclipse = EclipseController()
    eclipse.state = .ambient
    return ZStack {
        EclipseBackground()
        ScreenScaffold(
            title: "Your circle",
            eyebrow: "Call order",
            headerAccessory: { StatusPill.protected }
        ) {
            VStack(spacing: Spacing.m) {
                ContactRow(name: "Maya Patel", relationship: "Sister", action: {})
                ContactRow(name: "David Chen", relationship: "Partner", action: {})
            }
        } bottomBar: {
            PrimaryButton("Add a contact", systemImage: "person.badge.plus") {}
        }
    }
    .environment(eclipse)
    .preferredColorScheme(.dark)
}

/// Opaque black under a bottom action bar, feathering to clear above it. Content that scrolls behind a
/// pinned action or the tab bar fades out instead of colliding with it.
struct BottomFade: View {
    /// When set, the fade is this tall and everything below it is opaque. For a bar whose first control is
    /// translucent (the slide), so nothing scrolling behind shows through it.
    var feather: CGFloat?

    var body: some View {
        if let feather {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, Color.rm.void], startPoint: .top, endPoint: .bottom)
                    .frame(height: feather)
                Color.rm.void
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        } else {
            proportional
        }
    }

    private var proportional: some View {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0.0),
                .init(color: Color.rm.void.opacity(Metrics.bottomFadeMidOpacity), location: 0.3),
                .init(color: Color.rm.void, location: 0.55),
                .init(color: Color.rm.void, location: 1.0),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
