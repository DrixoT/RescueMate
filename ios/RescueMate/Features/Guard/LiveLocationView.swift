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
    /// Share of the visible height the map takes.
    private let mapShare: CGFloat = 0.4

    private var isCurrent: Bool { fix.map { Date.now.timeIntervalSince($0.timestamp) < staleAfter } ?? false }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.xl) {
                heading
                if let fix {
                    mapCard(fix)
                }
                state
                truth
            }
            .padding(.horizontal, Spacing.gutter)
            .padding(.top, Spacing.s)
            .padding(.bottom, Spacing.section)
        }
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

    private var heading: some View {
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
    }

    private var title: String {
        guard let fix else { return "Your location" }
        return place ?? fix.readable
    }

    // MARK: - Map

    /// The dark map set into one glass card, with how sure the phone is and when it last knew under it
    /// (frame B5).
    private func mapCard(_ fix: Coordinate) -> some View {
        VStack(spacing: 0) {
            map(fix)
                .containerRelativeFrame(.vertical) { height, _ in height * mapShare }
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: Radius.card, topTrailingRadius: Radius.card,
                                                  style: .continuous))
            Rectangle()
                .fill(Color.rm.line)
                .frame(height: Stroke.hairline)
                .accessibilityHidden(true)
            readings(fix)
                .padding(Spacing.l)
        }
        .glassSurface()
        .transition(.opacity)
    }

    private func map(_ fix: Coordinate) -> some View {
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
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Map of your location")
        .accessibilityValue(place ?? fix.readable)
        // The one floating control: a glass capsule over the map, opposite Apple's attribution.
        .overlay(alignment: .bottomTrailing) {
            Button("Centre on me", systemImage: "location.fill") { center(on: fix) }
                .labelStyle(.iconOnly)
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.rm.textPrimary)
                .frame(width: Metrics.minHitTarget, height: Metrics.minHitTarget)
                .glassCapsule(interactive: true)
                .padding(Spacing.m)
        }
    }

    // MARK: - Details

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
            if fix == nil {
                searching
            } else if !isCurrent {
                Label("This is where you were last seen. RescueMate is looking for a fresh fix.",
                      systemImage: "exclamationmark.triangle.fill")
                    .textStyle(.footnote)
                    .foregroundStyle(Color.rm.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Accuracy and last update as telemetry: a mono label, the value in SF Pro, and what it means.
    /// Side by side; stacked at accessibility sizes so neither value is squeezed.
    private func readings(_ fix: Coordinate) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let age = max(0, context.date.timeIntervalSince(fix.timestamp))
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: Spacing.l))
                : AnyLayout(HStackLayout(alignment: .top, spacing: Spacing.l))
            layout {
                readout("Accuracy", systemImage: "scope", tint: Color.rm.textTertiary,
                        value: "\(fix.accuracy.formatted(.number.precision(.fractionLength(0)))) m",
                        detail: fix.accuracy <= preciseAccuracy ? "Precise" : "Approximate")
                // "Now" while the fix is fresh, never "0 sec ago".
                readout("Updated", systemImage: "clock", tint: isCurrent ? Color.rm.signal : Color.rm.amber,
                        value: age < 5 ? "Now" : age < 60 ? "\(Int(age)) sec ago" : "\(Int(age / 60)) min ago",
                        detail: fix.timestamp.formatted(date: .omitted, time: .shortened))
            }
        }
    }

    private func readout(_ label: String, systemImage: String, tint: Color, value: String,
                         detail: String) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            TelemetryLabel(label, color: tint, systemImage: systemImage)
            Text(value)
                .textStyle(.sectionTitle)
                .monospacedDigit()
                .foregroundStyle(Color.rm.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Text(detail)
                .textStyle(.footnote)
                .foregroundStyle(Color.rm.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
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
