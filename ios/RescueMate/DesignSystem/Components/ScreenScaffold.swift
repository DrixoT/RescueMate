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
        .pinnedBottomBar {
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

// MARK: - Pinned bottom bar (DESIGN.md §4)

extension View {
    /// A scroll view's pinned bottom bar. The scroll viewport ends at the bar's top edge with a soft mask fade,
    /// so content fades out above the bar instead of running under a painted band; nothing at rest is ever
    /// sliced by the bar. Content needs bottom padding of at least `Metrics.viewportFade` so its end rests
    /// clear of the fade.
    func pinnedBottomBar<Bar: View>(@ViewBuilder _ bar: () -> Bar) -> some View {
        modifier(PinnedBottomBar(bar: bar()))
    }
}

private struct PinnedBottomBar<Bar: View>: ViewModifier {
    let bar: Bar

    func body(content: Content) -> some View {
        content
            // The mask is the viewport. Its bottom is laid out inside the safe area, which the inset below
            // already ends at the bar's top edge (or at the tab bar), so it is opaque and then a fade, and
            // everything past it, behind the bar, is not drawn. The bar needs no background of its own. Its top
            // runs to the screen's edge, so what a screen draws behind the status bar (a scrim) is not cut off
            // at the safe-area line.
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: Metrics.viewportFade)
                }
                .ignoresSafeArea(edges: .top)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { bar }
    }
}
