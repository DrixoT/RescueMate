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
        GlassEffectContainer(spacing: Spacing.m) {
            VStack(spacing: Spacing.m) {
                bottomBar()
            }
            .padding(Spacing.l)
            .frame(maxWidth: .infinity)
            .liquidGlassChrome(cornerRadius: Radius.card)
        }
        .padding(.horizontal, Spacing.gutter)
        .padding(.top, Spacing.s)
        .padding(.bottom, Spacing.s)
        .background(alignment: .bottom) {
            EclipseScrim(placement: .bottom)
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
