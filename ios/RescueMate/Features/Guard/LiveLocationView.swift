import MapKit
import RescueMateCore
import SwiftUI

/// Where you are now, how sure the phone is, and when it last knew, with the plain truth about who can see
/// it: your circle, only during an emergency. Pushed from Guard as `GuardRoute.liveLocation`.
struct LiveLocationView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var access: LocationAccess?
    @State private var fix: Coordinate?
    @State private var place: String?
    @State private var problem: String?
    @State private var camera: MapCameraPosition = .automatic
    @State private var hasCentered = false
    @State private var isRequesting = false
    @State private var isTakingLong = false

    /// After this a fix is shown as "last known", never as where you are now.
    private let staleAfter: TimeInterval = 120
    /// How long to look before suggesting the sky.
    private let patience: Duration = .seconds(15)
    private let minimumSpan: Double = 400
    /// Below this many metres a fix is good enough to find someone at a door.
    private let preciseAccuracy: Double = 20
    /// Share of the screen the map takes, and the smaller gap left when there's no map yet.
    private let mapShare: CGFloat = 0.46
    private let emptyMapShare: CGFloat = 0.2
    /// How far the map's attribution is lifted, so it clears the bottom fade (the last 14% of the map) on
    /// every iPhone height.
    private let attributionLift: CGFloat = Spacing.hero + Spacing.s

    private var isCurrent: Bool { fix.map { Date.now.timeIntervalSince($0.timestamp) < staleAfter } ?? false }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                mapArea
                    .containerRelativeFrame(.vertical) { height, _ in height * (fix == nil ? emptyMapShare : mapShare) }
                details
                    .padding(.horizontal, Spacing.gutter)
                    .padding(.bottom, Spacing.section)
            }
        }
        .ignoresSafeArea(edges: .top)
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom, spacing: 0) { shareBar }
        .animation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion), value: fix == nil)
        .animation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion), value: access)
        .task { await watchAccess() }
        .task(id: access) { await watchLocations() }
        .task(id: fix?.geocodeKey) {
            guard let fix else { return }
            let name = await placeName(for: fix)
            withAnimation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion)) { place = name }
        }
        .task(id: fix == nil) {
            isTakingLong = false
            guard fix == nil else { return }
            try? await Task.sleep(for: patience)
            if fix == nil { isTakingLong = true }
        }
        .eclipse(.ambient)
    }

    // MARK: - Map

    @ViewBuilder private var mapArea: some View {
        if let fix {
            Map(position: $camera, interactionModes: [.pan, .zoom]) {
                MapCircle(center: fix.clCoordinate, radius: fix.accuracy)
                    .foregroundStyle(isCurrent ? Color.rm.pinkSoft : Color.rm.neutralSoft)
                    .stroke(isCurrent ? Color.rm.pink : Color.rm.lineStrong, lineWidth: Stroke.hairline)
                Annotation("You", coordinate: fix.clCoordinate, anchor: .center) {
                    LocationDot(isCurrent: isCurrent)
                }
            }
            .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
            .mapControls {}
            // Apple's logo and Legal link sit above the fade, fully legible; the map dissolves below them.
            .safeAreaPadding(.bottom, attributionLift)
            .mask {
                LinearGradient(stops: [.init(color: .black, location: 0.86), .init(color: .clear, location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .overlay(alignment: .bottomTrailing) {
                Button("Centre on me", systemImage: "location.fill") { center(on: fix) }
                    .labelStyle(.iconOnly)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.rm.textPrimary)
                    .frame(width: Metrics.minHitTarget, height: Metrics.minHitTarget)
                    .liquidGlassChrome(cornerRadius: Radius.chip, interactive: true)
                    .padding(.trailing, Spacing.gutter)
                    .padding(.bottom, attributionLift + Spacing.xxl)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Map of your location")
            .accessibilityValue(place ?? fix.readable)
            .transition(.opacity)
        } else {
            Color.clear
        }
    }

    // MARK: - Details

    private var details: some View {
        VStack(alignment: .leading, spacing: Spacing.xl) {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                TelemetryLabel(fix == nil || isCurrent ? "Live location" : "Last known location",
                               color: fix != nil && !isCurrent ? Color.rm.amber : Color.rm.textTertiary)
                Text(title)
                    .textStyle(.screenTitle)
                    .foregroundStyle(Color.rm.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
                    .accessibilityAddTraits(.isHeader)
            }

            state

            truth
        }
    }

    private var title: String {
        guard let fix else { return "Your location" }
        return place ?? fix.readable
    }

    @ViewBuilder private var state: some View {
        switch access {
        case .denied:
            ReadinessRow(title: "Location is off for RescueMate",
                         detail: "Turn it on in Settings so your circle can find you in an emergency.",
                         actionLabel: "Turn on", systemImage: "location.slash.fill") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
        case .notDetermined:
            VStack(alignment: .leading, spacing: Spacing.m) {
                Text("RescueMate needs your location to tell your circle where you are when you need help.")
                    .textStyle(.callout)
                    .foregroundStyle(Color.rm.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                PrimaryButton("Allow location", systemImage: "location.fill", isLoading: isRequesting) {
                    Task { await requestAccess() }
                }
                problemNote
            }
        case nil, .whileUsing, .always:
            if let fix {
                readings(fix)
            } else {
                searching
            }
        }
    }

    private func readings(_ fix: Coordinate) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let age = max(0, context.date.timeIntervalSince(fix.timestamp))
            // Side by side at equal height; stacked at accessibility sizes so the hero numbers never shrink or clip.
            let isStacked = dynamicTypeSize.isAccessibilitySize
            let tiles = isStacked
                ? AnyLayout(VStackLayout(spacing: Spacing.m))
                : AnyLayout(HStackLayout(alignment: .top, spacing: Spacing.m))
            VStack(alignment: .leading, spacing: Spacing.m) {
                tiles {
                    VitalTile(label: "Accuracy", systemImage: "scope",
                              value: fix.accuracy.formatted(.number.precision(.fractionLength(0))), unit: "m",
                              caption: fix.accuracy <= preciseAccuracy ? "Precise" : "Approximate",
                              fillHeight: !isStacked)
                    VitalTile(label: "Updated", systemImage: "clock",
                              // "Now" while the fix is fresh, never "0 sec ago".
                              value: age < 5 ? "Now" : age < 60 ? "\(Int(age))" : "\(Int(age / 60))",
                              unit: age < 5 ? nil : age < 60 ? "sec ago" : "min ago",
                              caption: fix.timestamp.formatted(date: .omitted, time: .shortened),
                              accentColor: isCurrent ? Color.rm.signal : Color.rm.amber,
                              fillHeight: !isStacked)
                }
                .fixedSize(horizontal: false, vertical: !isStacked)
                if !isCurrent {
                    Label("This is where you were last seen. RescueMate is looking for a fresh fix.",
                          systemImage: "exclamationmark.triangle.fill")
                        .textStyle(.footnote)
                        .foregroundStyle(Color.rm.amber)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var searching: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            HStack(spacing: Spacing.m) {
                ProgressView().tint(Color.rm.textSecondary)
                Text(isTakingLong ? "Still looking. Moving near a window or outside helps."
                                  : "Finding your location")
                    .textStyle(.callout)
                    .foregroundStyle(Color.rm.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
            }
            problemNote
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var problemNote: some View {
        if let problem {
            Label(problem, systemImage: "exclamationmark.triangle.fill")
                .textStyle(.footnote)
                .foregroundStyle(Color.rm.amber)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var truth: some View {
        GlassCard {
            HStack(alignment: .top, spacing: Spacing.m) {
                Image(systemName: "lock.fill")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.rm.textSecondary)
                    .frame(width: Metrics.iconLarge)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Text("Shared only in an emergency")
                        .textStyle(.headline)
                        .foregroundStyle(Color.rm.textPrimary)
                    Text(model.emergency.state.isIdle
                         ? "Your circle sees where you are only while they're being alerted. Right now, nobody can."
                         : "Your circle can see where you are until you tell them you're safe.")
                        .textStyle(.footnote)
                        .foregroundStyle(Color.rm.textSecondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// The share action is pinned above the tab bar on a fade to black, like every pinned action
    /// (`ScreenScaffold`): it can never sit flush against the tab bar, and the details scroll away beneath it.
    @ViewBuilder private var shareBar: some View {
        if let fix, let url = fix.mapsURL {
            ShareLink(item: url, message: Text("Here's where I am.")) {
                Label("Send my location", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.rmSecondary)
            .accessibilityHint("Sends a map link to someone you choose.")
            .padding(.horizontal, Spacing.gutter)
            .padding(.top, Spacing.xl)
            .padding(.bottom, Spacing.l)
            .frame(maxWidth: .infinity)
            .background(alignment: .bottom) {
                BottomFade()
                    .ignoresSafeArea(edges: .bottom)
            }
            .transition(.opacity)
        }
    }

    // MARK: - Data

    private func watchAccess() async {
        for await value in model.env.location.access() { access = value }
    }

    private func watchLocations() async {
        guard access == .whileUsing || access == .always else { return }
        if fix == nil, let known = model.location, known.isUsable { accept(known) }
        do {
            accept(try await model.env.location.currentLocation())
        } catch {
            problem = error.localizedDescription
        }
        for await next in model.env.location.locations() { accept(next) }
    }

    private func accept(_ coordinate: Coordinate) {
        guard coordinate.isUsable else { return }
        problem = nil
        withAnimation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion)) { fix = coordinate }
        if !hasCentered {
            hasCentered = true
            camera = .region(coordinate.region(minimumSpan: minimumSpan))
        }
    }

    private func center(on fix: Coordinate) {
        withAnimation(Motion.resolved(Motion.morph, reduceMotion: reduceMotion)) {
            camera = .region(fix.region(minimumSpan: minimumSpan))
        }
    }

    private func requestAccess() async {
        isRequesting = true
        defer { isRequesting = false }
        access = await model.env.location.requestAccess(always: false)
        if access == .notDetermined {
            do { accept(try await model.env.location.currentLocation()) } catch { problem = error.localizedDescription }
        }
    }
}

#Preview("Live") {
    NavigationStack { LiveLocationView() }.previewApp(.location)
}

#Preview("Location off") {
    NavigationStack { LiveLocationView() }.previewApp(.guardAttention)
}
