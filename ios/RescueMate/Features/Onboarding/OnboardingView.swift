import SwiftUI

/// First-run introduction under the hero orb (DESIGN.md §7.1). Three finger-driven pages: what RescueMate
/// does, how it works, and what setup asks for. The orb stays put; only the words below its rim change.
struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var currentPage: Int
    @State private var scrolledPage: Int?
    @State private var scrollProgress: CGFloat
    @State private var hasAppeared = false

    private let pages = OnboardingPage.all

    init(initialPage: Int? = nil) {
        let resolved = Self.clampedPage(initialPage ?? Self.launchPage() ?? 0)
        _currentPage = State(initialValue: resolved)
        _scrolledPage = State(initialValue: resolved)
        _scrollProgress = State(initialValue: CGFloat(resolved))
    }

    private var isLastPage: Bool {
        currentPage == pages.count - 1
    }

    /// At accessibility sizes the words need the whole screen, so the orb gives way to the calm sky and the
    /// words stack from under the status bar; no text ever sits on the rim.
    private var isStacked: Bool { dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        // The outer reader keeps the real safe-area insets; the inner one fills the screen, so its size is the
        // Eclipse's own and the words can start below the hero rim on every iPhone.
        GeometryReader { safe in
            let insets = safe.safeAreaInsets
            fullScreen(topSafe: insets.top, bottomSafe: insets.bottom)
        }
        .eclipse(isStacked ? .ambient : .hero)
        .onAppear {
            if scrolledPage != currentPage {
                scrolledPage = currentPage
            }
            guard !hasAppeared else { return }
            withAnimation(Motion.resolved(Motion.settle, reduceMotion: reduceMotion)) {
                hasAppeared = true
            }
        }
    }

    private func fullScreen(topSafe: CGFloat, bottomSafe: CGFloat) -> some View {
        GeometryReader { screen in
            let rimBottom = EclipseGeometry.heroOrbCenter(in: screen.size).y
                + EclipseGeometry.heroOrbDiameter(in: screen.size) / 2
            let wordsTop = isStacked ? topSafe + Spacing.l : rimBottom + Spacing.xxl

            VStack(spacing: 0) {
                brandLine
                    .padding(.horizontal, Spacing.gutter)
                    .padding(.bottom, Spacing.l)
                    .opacity(hasAppeared || reduceMotion ? 1 : 0)

                pager

                pageIndicator
                    .padding(.horizontal, Spacing.gutter)
                    .padding(.top, Spacing.s)

                bottomActions
                    .padding(.bottom, bottomSafe + Spacing.l)
            }
            .padding(.top, wordsTop)
            .frame(width: screen.size.width, height: screen.size.height)
        }
        .ignoresSafeArea()
    }

    // MARK: - Brand

    /// The wordmark as a tracked telemetry line under the orb, as on sign-in.
    private var brandLine: some View {
        TelemetryLabel("RescueMate", large: true, color: Color.rm.textSecondary)
            .frame(maxWidth: .infinity)
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: - Pages

    private var pager: some View {
        GeometryReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 0) {
                    ForEach(Array(pages.enumerated()), id: \.offset) { index, page in
                        pageView(page, index: index, containerHeight: proxy.size.height)
                            .containerRelativeFrame(.horizontal)
                            .id(index)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $scrolledPage)
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                let width = max(geometry.containerSize.width, 1)
                return geometry.contentOffset.x / width
            } action: { _, newProgress in
                let maxIndex = CGFloat(pages.count - 1)
                scrollProgress = min(max(newProgress, 0), maxIndex)
            }
            .onChange(of: scrolledPage) { _, newValue in
                guard let newValue, newValue != currentPage else { return }
                currentPage = newValue
                Haptics.shared.selection()
            }
        }
    }

    private func pageView(_ page: OnboardingPage, index: Int, containerHeight: CGFloat) -> some View {
        let distance = scrollProgress - CGFloat(index)
        let clampedDistance = min(abs(distance), 1)
        // The words follow the finger: a page fades as it leaves and settles as it arrives, so two pages are
        // never legible at once while the orb above holds still.
        let contentOpacity: Double = reduceMotion
            ? 1.0
            : (hasAppeared ? 1.0 - Double(clampedDistance) : 0.0)
        let verticalDrift: CGFloat = reduceMotion
            ? 0
            : (hasAppeared ? clampedDistance * Spacing.m : Motion.staggerRise)

        return ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: Spacing.l) {
                VStack(spacing: Spacing.m) {
                    Text(page.title)
                        .textStyle(.screenTitle)
                        .foregroundStyle(Color.rm.textPrimary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)

                    if let lead = page.lead {
                        Text(lead)
                            .textStyle(.body)
                            .foregroundStyle(Color.rm.textSecondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity)

                if !page.lines.isEmpty {
                    VStack(alignment: .leading, spacing: Spacing.l) {
                        ForEach(Array(page.lines.enumerated()), id: \.offset) { lineIndex, line in
                            featureLine(line, index: lineIndex)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .opacity(contentOpacity)
            .offset(y: verticalDrift)
            .padding(.horizontal, Spacing.gutter)
            .padding(.bottom, Spacing.s)
            .frame(minHeight: containerHeight, alignment: .top)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollContentBackground(.hidden)
    }

    private func featureLine(_ line: OnboardingLine, index: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.m) {
            Image(systemName: line.systemImage)
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.rm.textSecondary)
                .frame(width: Metrics.iconLarge, alignment: .center)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(line.title)
                    .textStyle(.headline)
                    .foregroundStyle(Color.rm.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(line.detail)
                    .textStyle(.callout)
                    .foregroundStyle(Color.rm.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .staggerReveal(index: index)
    }

    // MARK: - Finger-Driven Page Indicator

    private var pageIndicator: some View {
        HStack(spacing: Spacing.s) {
            ForEach(0..<pages.count, id: \.self) { index in
                let proximity: CGFloat = reduceMotion
                    ? (index == currentPage ? 1 : 0)
                    : max(0, 1 - abs(scrollProgress - CGFloat(index)))
                let width = Metrics.statusDotSize + (Spacing.xxl - Metrics.statusDotSize) * proximity
                let fillOpacity = Metrics.disabledOpacity + (1.0 - Metrics.disabledOpacity) * Double(proximity)

                Capsule(style: .continuous)
                    .fill(Color.rm.textPrimary.opacity(fillOpacity))
                    .frame(width: width, height: Metrics.statusDotSize)
                    .onTapGesture {
                        goToPage(index)
                    }
            }
        }
        .frame(minHeight: Metrics.minHitTarget, alignment: .center)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Onboarding page")
        .accessibilityValue("Page \(currentPage + 1) of \(pages.count), \(pages[currentPage].title)")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                goToPage(min(pages.count - 1, currentPage + 1))
            case .decrement:
                goToPage(max(0, currentPage - 1))
            @unknown default:
                break
            }
        }
    }

    // MARK: - Bottom Actions

    private var bottomActions: some View {
        VStack(spacing: Spacing.m) {
            PrimaryButton(isLastPage ? "Get protected" : "Continue") {
                if isLastPage {
                    Haptics.shared.selection()
                    model.completeOnboarding()
                } else {
                    goToPage(currentPage + 1)
                }
            }

            QuietButton("I already have an account") {
                Haptics.shared.selection()
                model.completeOnboarding()
            }
        }
        .padding(.horizontal, Spacing.gutter)
        .padding(.top, Spacing.l)
    }

    // MARK: - Navigation Helpers

    private func goToPage(_ target: Int) {
        let clamped = Self.clampedPage(target)
        guard clamped != currentPage else { return }
        Haptics.shared.selection()
        withAnimation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion)) {
            currentPage = clamped
            scrolledPage = clamped
            scrollProgress = CGFloat(clamped)
        }
    }

    private static func clampedPage(_ value: Int) -> Int {
        min(max(value, 0), OnboardingPage.all.count - 1)
    }

    private static func launchPage() -> Int? {
        let arguments = ProcessInfo.processInfo.arguments
        #if !DEBUG
        guard arguments.contains("-demo") else { return nil }
        #endif
        guard let index = arguments.firstIndex(of: "-onboarding-page"),
              arguments.indices.contains(index + 1) else {
            return nil
        }
        switch arguments[index + 1].lowercased() {
        case "0", "what": return 0
        case "1", "how": return 1
        case "2", "needs": return 2
        default: return nil
        }
    }
}

// MARK: - Onboarding Copy Model

private struct OnboardingLine {
    let systemImage: String
    let title: String
    let detail: String
}

private struct OnboardingPage {
    let title: String
    let lead: String?
    let lines: [OnboardingLine]

    static let all: [OnboardingPage] = [
        OnboardingPage(
            title: "When seconds matter",
            lead: "RescueMate notices a fall while it is open, an unusual heart rate from your sensor, or your SOS, then alerts the people you trust.",
            lines: []
        ),
        OnboardingPage(
            title: "How it works",
            lead: nil,
            lines: [
                OnboardingLine(
                    systemImage: "waveform",
                    title: "Speak",
                    detail: "Ask the assistant for help hands-free, or hold the orb for SOS."
                ),
                OnboardingLine(
                    systemImage: "location.fill",
                    title: "Locate",
                    detail: "Your live position is shared only when an alert goes out."
                ),
                OnboardingLine(
                    systemImage: "bell.and.waves.left.and.right.fill",
                    title: "Alert",
                    detail: "We call your circle in order and text everyone your details."
                ),
            ]
        ),
        OnboardingPage(
            title: "What it needs",
            lead: "Nothing is asked until you tap Allow during setup.",
            lines: [
                OnboardingLine(
                    systemImage: "person.2.fill",
                    title: "A trusted contact",
                    detail: "At least one person to call first if you need help."
                ),
                OnboardingLine(
                    systemImage: "location.fill",
                    title: "Your location",
                    detail: "So your circle knows where to find you."
                ),
                OnboardingLine(
                    systemImage: "bell.fill",
                    title: "Notifications",
                    detail: "So we can check if you're OK before alerting."
                ),
            ]
        ),
    ]
}

// MARK: - Previews

#Preview("Onboarding · Page 1") {
    OnboardingView(initialPage: 0)
        .previewApp(.onboarding)
}

#Preview("Onboarding · Page 2") {
    OnboardingView(initialPage: 1)
        .previewApp(.onboarding)
}

#Preview("Onboarding · Page 3") {
    OnboardingView(initialPage: 2)
        .previewApp(.onboarding)
}

#Preview("Onboarding · AX3") {
    OnboardingView(initialPage: 1)
        .previewApp(.onboarding)
        .environment(\.dynamicTypeSize, .accessibility3)
}
