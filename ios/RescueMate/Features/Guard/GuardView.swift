import RescueMateCore
import SwiftUI
import UIKit

/// Home screen over the living Eclipse orb (DESIGN.md §7.4).
/// The Eclipse orb itself is the SOS control; `SOSCore` shares the exact full-screen geometry
/// constants so its 60-tick ring and progress arc coincide with the corona on every iPhone size.
struct GuardView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var holdProgress: Double = 0
    @State private var isTriggeringSOS = false
    @State private var hasArrived = false
    @State private var heartSamples: [Double] = []
    @State private var placeName: String?
    @State private var showingPauseConfirmation = false
    @State private var showingEmptyCircleSOS = false
    @State private var requestingPermission: Permission?
    /// Bumped by the status pill to bring the first card that needs attention into view.
    @State private var attentionRequest = 0

    private static let maxHeartSamples = 16
    private static let cardsAnchor = "guard.cards"

    private var isProtectionOn: Bool {
        model.data.settings.isProtectionOn
    }

    /// True only while Guard is the visible screen so covered tabs never overwrite an active emergency.
    private var isGuardVisible: Bool {
        model.emergency.state.isIdle
            && model.incomingAlert == nil
            && model.selectedTab == .guard
            && model.guardPath.isEmpty
    }

    private var eclipseState: EclipseState {
        if isTriggeringSOS {
            return .charging(progress: 1.0)
        }
        if holdProgress > 0 {
            return .charging(progress: holdProgress)
        }
        guard isProtectionOn else { return .paused }
        // The pulse ring and heartbeat line follow a real reading only; no sensor, no beat.
        let heartRate = model.emergency.heartRate.map { Double($0.bpm) }
        return needsAttention ? .attention(heartRate: heartRate) : .guarding(heartRate: heartRate)
    }

    private var needsAttention: Bool { model.needsAttention }

    /// Something sits above the tiles (a readiness banner, a storage problem, the paused notice): the tiles go
    /// compact so everything still fits above the tab bar.
    private var hasBanner: Bool {
        !model.readiness.isEmpty || model.storageProblem != nil || !isProtectionOn
    }

    var body: some View {
        // The outer reader keeps the real safe-area insets (status bar, tab bar); the inner one fills
        // the whole screen so the SOS control can sit exactly on the Eclipse orb.
        GeometryReader { safe in
            let insets = safe.safeAreaInsets
            fullScreen(topSafe: insets.top, bottomSafe: insets.bottom)
        }
        .eclipse(eclipseState, isActive: isGuardVisible)
        .onAppear {
            seedHeartRateIfNeeded()
            if !hasArrived {
                withAnimation(Motion.resolved(Motion.settle, reduceMotion: reduceMotion)) {
                    hasArrived = true
                }
            }
        }
        .onChange(of: model.emergency.heartRate) { _, sample in
            appendHeartRate(sample)
        }
        .onChange(of: model.emergency.state) { _, newState in
            // A completed hold keeps its "Starting alert" look while Guard fades out under the countdown (clearing
            // it here snapped the prompt back mid-fade); it is ready again once the emergency is over.
            holdProgress = 0
            if newState.isIdle { isTriggeringSOS = false }
        }
        .task(id: model.location) {
            await resolveLocationName()
        }
        .confirmationDialog(
            "Pause automatic protection?",
            isPresented: $showingPauseConfirmation,
            titleVisibility: .visible
        ) {
            Button("Pause protection") {
                Haptics.shared.selection()
                model.setProtection(false)
            }
            Button("Keep protection on", role: .cancel) {}
        } message: {
            Text("Fall and unusual heart-rate detection will turn off until you resume. Holding SOS on this screen still works.")
        }
        .sheet(isPresented: $showingEmptyCircleSOS) {
            emptyCircleSOSSheet
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
                .preferredColorScheme(.dark)
        }
    }

    private func fullScreen(topSafe: CGFloat, bottomSafe: CGFloat) -> some View {
        GeometryReader { screen in
            let globalOriginY = screen.frame(in: .global).minY
            let fullSize = CGSize(
                width: screen.size.width,
                height: screen.size.height + globalOriginY
            )
            let orbCenterGlobal = EclipseGeometry.guardOrbCenter(in: fullSize)
            let orbCenter = CGPoint(
                x: orbCenterGlobal.x,
                y: orbCenterGlobal.y - globalOriginY
            )
            let orbDiameter = EclipseGeometry.guardOrbDiameter(in: fullSize)

            ZStack(alignment: .top) {
                // Pinned to the Eclipse orb in every layout: only the cards below it scroll.
                sosControl(diameter: orbDiameter)
                    .position(orbCenter)
                    .opacity(hasArrived || reduceMotion ? 1 : 0)
                    .scaleEffect(hasArrived || reduceMotion ? 1 : 0.94)
                    .accessibilitySortPriority(2)

                cardsArea(top: orbCenter.y + orbDiameter / 2 + Spacing.s, bottomSafe: bottomSafe)
                    .accessibilitySortPriority(1)

                topBar(topSafe: topSafe)
                    .opacity(hasArrived || reduceMotion ? 1 : 0)
                    .offset(y: hasArrived || reduceMotion ? 0 : -Motion.staggerRise * 0.5)
                    .accessibilitySortPriority(3)
            }
            // VoiceOver and Full Keyboard Access move top to bottom: status, SOS, then the cards, even
            // though the top bar is drawn last so it stays above the scrolling cards.
            .accessibilityElement(children: .contain)
            .frame(width: screen.size.width, height: screen.size.height)
        }
        .ignoresSafeArea()
    }

    // MARK: - Top Bar

    private func topBarRow(_ mark: some View) -> some View {
        HStack(spacing: Spacing.m) {
            mark
            Spacer(minLength: Spacing.s)
            statusControl
                .fixedSize()
                .layoutPriority(1)
        }
    }

    private func topBar(topSafe: CGFloat) -> some View {
        // One row: the status always shows in full and wins the space; the wordmark takes what is left and
        // may shrink to its minimum scale, which holds beside every status on a 375 pt phone. Only at
        // accessibility text sizes does it give way to its ring mark.
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                topBarRow(Wordmark(showText: false))
            } else {
                topBarRow(Wordmark())
            }
        }
        .padding(.horizontal, Spacing.gutter)
        .padding(.top, topSafe + Spacing.s)
        .padding(.bottom, Spacing.m)
        .background(alignment: .top) {
            EclipseScrim(placement: .top)
                .frame(height: topSafe + Metrics.scrimEdgeHeight * 0.72)
                .ignoresSafeArea(edges: .top)
        }
    }

    private var statusControl: some View {
        Button {
            if !isProtectionOn {
                resumeProtection()
            } else if needsAttention {
                Haptics.shared.selection()
                attentionRequest += 1
            } else {
                Haptics.shared.selection()
                showingPauseConfirmation = true
            }
        } label: {
            Group {
                if !isProtectionOn {
                    StatusPill.paused
                } else if needsAttention {
                    // Short on purpose; the accessibility label says "Needs attention" in full.
                    StatusPill("Attention", tone: .amber, systemImage: "exclamationmark.triangle.fill")
                } else {
                    StatusPill.protected
                }
            }
            .frame(minWidth: Metrics.minHitTarget, minHeight: Metrics.minHitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(TactileControlButtonStyle())
        .accessibilityLabel(statusAccessibilityLabel)
        .accessibilityHint(statusAccessibilityHint)
    }

    private var statusAccessibilityLabel: String {
        if !isProtectionOn { return "Status: Paused" }
        return needsAttention ? "Status: Needs attention" : "Status: Protected"
    }

    private var statusAccessibilityHint: String {
        if !isProtectionOn { return "Double-tap to resume automatic protection" }
        return needsAttention
            ? "Double-tap to see what needs attention"
            : "Double-tap to pause automatic protection"
    }

    private func resumeProtection() {
        Haptics.shared.selection()
        model.setProtection(true)
        UIAccessibility.post(notification: .announcement, argument: "Protection resumed")
    }

    // MARK: - Cards

    /// The cards below the orb. They scroll only inside this area, which starts under the orb and ends
    /// above the tab bar, so nothing slides under the SOS control or collides with the tab bar. When
    /// everything fits, the cards rest at the bottom of the area.
    private func cardsArea(top: CGFloat, bottomSafe: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: Spacing.m) {
                    if !isProtectionOn {
                        pausedNotice
                            .staggerReveal(index: 0)
                    }

                    if let storageProblem = model.storageProblem {
                        ReadinessRow(
                            title: "Saved details need attention",
                            detail: storageProblem,
                            systemImage: "internaldrive"
                        )
                        .staggerReveal(index: 0)
                    }

                    readinessSection

                    vitalTilesRow
                        .staggerReveal(index: 1)

                    circleSummaryCard
                        .staggerReveal(index: 2)

                    // The accelerometer is read only while the app is on screen; say so, never imply more.
                    if isProtectionOn && model.data.settings.isFallDetectionOn {
                        Text("Falls are detected while RescueMate is open.")
                            .textStyle(.footnote)
                            .foregroundStyle(Color.rm.textSecondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity)
                            .staggerReveal(index: 3)
                    }
                }
                .padding(.horizontal, Spacing.gutter)
                .padding(.top, Spacing.s)
                .padding(.bottom, Metrics.viewportFade)
                // Fixing the banner's item brings up the next on a spring; the tiles move with it.
                .animation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion), value: model.readiness.first?.id)
                .id(Self.cardsAnchor)
            }
            .scrollContentBackground(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .defaultScrollAnchor(.bottom, for: .alignment)
            // The cards fade out at both ends of their area instead of passing under a black band: over a bright
            // corona a painted fade shows as a dark strip above the tab bar, a mask never does.
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, Color.rm.void], startPoint: .top, endPoint: .bottom)
                        .frame(height: Spacing.l)
                    Color.rm.void
                    LinearGradient(colors: [Color.rm.void, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: Metrics.viewportFade)
                }
            }
            .onChange(of: attentionRequest) { _, _ in
                withAnimation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion)) {
                    proxy.scrollTo(Self.cardsAnchor, anchor: .top)
                }
                let first = model.storageProblem != nil
                    ? "Saved details need attention"
                    : model.readiness.first?.title
                if let first {
                    UIAccessibility.post(notification: .announcement, argument: first)
                }
            }
        }
        .padding(.top, top)
        .padding(.bottom, bottomSafe)
    }

    /// One compact row at normal text sizes, no taller than its 44 pt Resume control, so the tiles and the
    /// circle card below it still rest above the tab bar; stacked at accessibility sizes.
    @ViewBuilder
    private var pausedNotice: some View {
        let message = Text("Fall and heart-rate watching paused. SOS still works.")
            .textStyle(.footnote)
            .foregroundStyle(Color.rm.textSecondary)
            .fixedSize(horizontal: false, vertical: true)

        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: Spacing.m) {
                message
                    .multilineTextAlignment(.center)
                SecondaryButton("Resume protection", systemImage: "checkmark.shield") {
                    resumeProtection()
                }
            }
        } else {
            HStack(spacing: Spacing.m) {
                message
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    resumeProtection()
                } label: {
                    HStack(spacing: Spacing.xs) {
                        Image(systemName: "checkmark.shield")
                            .font(.callout.weight(.semibold))
                            .accessibilityHidden(true)
                        Text("Resume")
                            .textStyle(.headline)
                    }
                    .foregroundStyle(Color.rm.textPrimary)
                    .padding(.horizontal, Spacing.l)
                    .frame(minHeight: Metrics.minHitTarget)
                    .glassCapsule(interactive: true)
                }
                .buttonStyle(TactileControlButtonStyle())
                .fixedSize()
                .accessibilityLabel("Resume protection")
            }
        }
    }

    // MARK: - SOS Control

    private func sosControl(diameter: CGFloat) -> some View {
        SOSCore(
            diameter: diameter,
            isLoading: isTriggeringSOS,
            // Covered by an incoming alert or the emergency layer: a hold in progress ends.
            isActive: isGuardVisible,
            onProgressChange: { progress in
                guard !isTriggeringSOS else { return }
                holdProgress = progress
            },
            onTrigger: {
                handleSOSTrigger()
            }
        )
    }

    private func handleSOSTrigger() {
        guard !model.data.contacts.isEmpty else {
            holdProgress = 0
            showingEmptyCircleSOS = true
            return
        }
        isTriggeringSOS = true
        model.emergency.triggerSOS()
    }

    // MARK: - Readiness Rows

    /// One banner: the first open item and the action that fixes it. Fixing it brings up the next.
    @ViewBuilder
    private var readinessSection: some View {
        if let first = model.readiness.first {
            let count = model.readiness.count
            // "+1 more" says another thing needs the person (not a step counter); fixing this one brings it up.
            readinessRow(for: first, counter: count > 1 ? "+\(count - 1) more" : nil)
                .id(first.id)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: Motion.staggerRise)))
                .staggerReveal(index: 0)
        }
    }

    @ViewBuilder
    private func readinessRow(for item: ReadinessItem, counter: String?) -> some View {
        let icon = readinessIcon(for: item.id)
        if let fix = item.fix {
            let actionLabel = readinessActionLabel(for: fix, kind: item.id)
            let isLoading: Bool = {
                if case .allow(let permission) = fix {
                    return requestingPermission == permission
                }
                return false
            }()
            ReadinessRow(
                title: item.title,
                detail: item.detail,
                actionLabel: actionLabel,
                systemImage: icon,
                isLoading: isLoading,
                counter: counter
            ) {
                performReadinessFix(fix)
            }
        } else {
            ReadinessRow(
                title: item.title,
                detail: item.detail,
                systemImage: icon
            )
        }
    }

    private func readinessIcon(for kind: ReadinessItem.Kind) -> String {
        switch kind {
        case .noContacts: "person.badge.plus"
        case .offline: "wifi.slash"
        case .location: "location.slash.fill"
        case .notifications: "bell.slash.fill"
        case .motion: "figure.fall"
        case .sensor: "heart.slash"
        }
    }

    /// Short verbs that say what the person gets, not where the fix lives.
    private func readinessActionLabel(for fix: ReadinessItem.Fix, kind: ReadinessItem.Kind) -> String {
        switch fix {
        case .addContact: model.data.contacts.isEmpty ? "Add a contact" : "Edit circle"
        case .allow: "Turn on"
        case .openSettings: kind == .offline ? "Connect" : "Turn on"
        case .connectSensor:
            if case .lost = model.sensor { "Reconnect" } else { "Pair" }
        }
    }

    private func performReadinessFix(_ fix: ReadinessItem.Fix) {
        guard case .allow(let permission) = fix else {
            Task { await model.performReadinessFix(fix, openURL: openURL) }
            return
        }
        guard requestingPermission == nil else { return }
        requestingPermission = permission
        Task {
            await model.performReadinessFix(fix, openURL: openURL)
            requestingPermission = nil
        }
    }

    // MARK: - Vitals Row (Heart Rate & Location)

    private var vitalTilesRow: some View {
        let isAccessible = dynamicTypeSize.isAccessibilitySize
        let layout = isAccessible
            ? AnyLayout(VStackLayout(spacing: Spacing.m))
            : AnyLayout(HStackLayout(alignment: .top, spacing: Spacing.m))

        return layout {
            heartRateTile(fillHeight: !isAccessible)
            locationTile(fillHeight: !isAccessible)
        }
        .fixedSize(horizontal: false, vertical: !isAccessible)
    }

    private func heartRateTile(fillHeight: Bool) -> some View {
        if let sample = model.emergency.heartRate {
            // Paused: nothing is watched, so no number is shown as if it were; "—" and "Not watching".
            guard isProtectionOn else {
                return VitalTile(
                    label: "Heart rate",
                    systemImage: "heart.fill",
                    value: nil,
                    emptyCaption: "Not watching",
                    accentColor: Color.rm.textTertiary,
                    fillHeight: fillHeight,
                isCompact: hasBanner,
                    action: openSensor
                )
            }
            return VitalTile(
                label: "Heart rate",
                systemImage: "heart.fill",
                value: "\(sample.bpm)",
                unit: "bpm",
                traceSamples: heartSamples,
                accentColor: Color.rm.textSecondary,
                fillHeight: fillHeight,
                isCompact: hasBanner,
                action: openSensor
            )
        }

        let icon: String
        let emptyCaption: String
        let accent: Color
        let isLoading: Bool

        switch model.sensor {
        case .none:
            icon = "heart.slash"
            emptyCaption = "Pair a sensor"
            accent = Color.rm.textTertiary
            isLoading = false
        case .connecting(let sensor):
            icon = "heart.fill"
            emptyCaption = "Connecting to \(sensor.name)"
            accent = Color.rm.textSecondary
            isLoading = true
        case .lost(let sensor):
            icon = "heart.slash"
            emptyCaption = "\(sensor.name) disconnected"
            accent = Color.rm.amber
            isLoading = false
        case .connected:
            icon = "heart.fill"
            emptyCaption = "Waiting for reading"
            accent = Color.rm.textSecondary
            isLoading = true
        }

        return VitalTile(
            label: "Heart rate",
            systemImage: icon,
            value: nil,
            emptyCaption: emptyCaption,
            accentColor: accent,
            fillHeight: fillHeight,
                isCompact: hasBanner,
            isLoading: isLoading,
            action: openSensor
        )
    }

    private func openSensor() {
        Haptics.shared.selection()
        model.guardPath.append(.sensor)
    }

    private func locationTile(fillHeight: Bool) -> some View {
        if let coordinate = model.location, coordinate.isValidLocation {
            return VitalTile(
                label: "Location",
                systemImage: "location.fill",
                value: placeName ?? coordinate.formattedCoordinates,
                caption: coordinate.formattedAccuracy,
                // Live location's own rule, so the tile says when the circle can see this.
                note: "Shared only while your circle is being alerted.",
                accentColor: Color.rm.textSecondary,
                valueStyle: .sectionTitle,
                fillHeight: fillHeight,
                isCompact: hasBanner
            ) {
                Haptics.shared.selection()
                model.guardPath.append(.liveLocation)
            }
        }

        let emptyCaption = model.permissions[.location] == .denied
            ? "Location off"
            : "Location unavailable"

        return VitalTile(
            label: "Location",
            systemImage: "location.slash",
            value: nil,
            emptyCaption: emptyCaption,
            accentColor: Color.rm.amber,
            valueStyle: .sectionTitle,
            fillHeight: fillHeight,
            isCompact: hasBanner
        ) {
            Haptics.shared.selection()
            model.guardPath.append(.liveLocation)
        }
    }

    // MARK: - Circle Summary Card

    private var circleSummaryCard: some View {
        let contacts = model.data.contacts
        let isEmpty = contacts.isEmpty
        let firstContact = contacts.first

        return Button {
            Haptics.shared.selection()
            model.selectedTab = .circle
        } label: {
            GlassCard(padding: Spacing.l, edgeTint: isEmpty ? Color.rm.amber : nil, interactive: true) {
                HStack(spacing: Spacing.m) {
                    if isEmpty {
                        ZStack {
                            Circle()
                                .fill(Color.rm.amberSoft)
                            Image(systemName: "person.badge.plus")
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(Color.rm.amber)
                        }
                        .frame(width: Metrics.avatarSize, height: Metrics.avatarSize)
                        .accessibilityHidden(true)
                    } else {
                        avatarStack(for: contacts)
                    }

                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        if isEmpty {
                            Text("No one in your circle")
                                .textStyle(.headline)
                                .foregroundStyle(Color.rm.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("Add someone so RescueMate can alert them")
                                .textStyle(.footnote)
                                .foregroundStyle(Color.rm.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            let count = contacts.count
                            Text("\(count) \(count == 1 ? "person" : "people") ready")
                                .textStyle(.headline)
                                .foregroundStyle(Color.rm.textPrimary)
                                .contentTransition(.numericText())
                                .fixedSize(horizontal: false, vertical: true)
                            if let first = firstContact {
                                Text("\(EmergencyHelpers.firstName(of: first.name)) is called first")
                                    .textStyle(.footnote)
                                    .foregroundStyle(Color.rm.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }

                    Spacer(minLength: Spacing.s)

                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(isEmpty ? Color.rm.amber : Color.rm.textTertiary)
                        .accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(TactileControlButtonStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(circleAccessibilityLabel(contacts: contacts))
        .accessibilityHint("Opens your Circle tab")
        .accessibilityAddTraits(.isButton)
    }

    private func avatarStack(for contacts: [EmergencyContact]) -> some View {
        let preview = Array(contacts.prefix(3))
        let size = Metrics.avatarSize - Spacing.s
        let overlap = -Spacing.s

        return HStack(spacing: overlap) {
            ForEach(Array(preview.enumerated()), id: \.element.id) { index, contact in
                ZStack {
                    Circle()
                        .fill(Color.rm.ink)
                    Circle()
                        .fill(Color.rm.neutralSoft)
                    Circle()
                        .strokeBorder(
                            contrast == .increased ? Color.rm.lineHighContrast : Color.rm.lineStrong,
                            lineWidth: Stroke.hairline
                        )
                    Text(initials(for: contact.name))
                        .textStyle(.telemetry)
                        .foregroundStyle(Color.rm.textPrimary)
                }
                .frame(width: size, height: size)
                .zIndex(Double(preview.count - index))
            }
        }
        .accessibilityHidden(true)
    }

    private func initials(for name: String) -> String {
        let parts = name.split(whereSeparator: \.isWhitespace).prefix(2)
        let letters = parts.compactMap(\.first).map(String.init).joined()
        return letters.isEmpty ? "?" : letters.uppercased()
    }

    private func circleAccessibilityLabel(contacts: [EmergencyContact]) -> String {
        guard let first = contacts.first else {
            return "No one in your circle. Add someone so RescueMate can alert them."
        }
        let count = contacts.count
        let people = "\(count) \(count == 1 ? "person" : "people") ready"
        return "\(people). \(EmergencyHelpers.firstName(of: first.name)) is called first."
    }

    // MARK: - Empty-Circle SOS Sheet

    private var emptyCircleSOSSheet: some View {
        VStack(alignment: .leading, spacing: Spacing.xl) {
            StatusPill("No circle", tone: .amber, systemImage: "person.slash.fill", isLive: false)

            VStack(alignment: .leading, spacing: Spacing.s) {
                Text("No one is in your circle")
                    .textStyle(.screenTitle)
                    .foregroundStyle(Color.rm.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)

                Text("Nobody is set up to receive alerts yet. Call \(model.emergencyNumber) directly if you need help now, or add someone to your circle.")
                    .textStyle(.body)
                    .foregroundStyle(Color.rm.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: Spacing.s)

            VStack(spacing: Spacing.m) {
                PrimaryButton("Call \(model.emergencyNumber)", systemImage: "phone.fill") {
                    showingEmptyCircleSOS = false
                    if let url = EmergencyHelpers.phoneURL(for: model.emergencyNumber) {
                        openURL(url)
                    }
                }

                SecondaryButton("Add a contact", systemImage: "person.badge.plus") {
                    showingEmptyCircleSOS = false
                    model.selectedTab = .circle
                }

                QuietButton("Cancel") {
                    showingEmptyCircleSOS = false
                }
            }
        }
        .padding(.horizontal, Spacing.gutter)
        .padding(.top, Spacing.xxl)
        .padding(.bottom, Spacing.l)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.rm.void.ignoresSafeArea())
    }

    // MARK: - Live Data Updates

    private func seedHeartRateIfNeeded() {
        if heartSamples.isEmpty, let current = model.emergency.heartRate {
            heartSamples = [Double(current.bpm)]
        }
    }

    private func appendHeartRate(_ sample: HeartRateSample?) {
        guard let sample else {
            heartSamples = []
            return
        }
        // While paused the trace holds still; it moves again the moment protection resumes.
        guard isProtectionOn else { return }
        heartSamples.append(Double(sample.bpm))
        if heartSamples.count > Self.maxHeartSamples {
            heartSamples.removeFirst(heartSamples.count - Self.maxHeartSamples)
        }
    }

    private func resolveLocationName() async {
        guard let coordinate = model.location, coordinate.isValidLocation else {
            placeName = nil
            return
        }
        if let cached = PlaceNameCache.shared.cachedPlace(for: coordinate) {
            placeName = cached.shortName
            return
        }
        if let resolved = await PlaceNameCache.shared.resolve(for: coordinate) {
            placeName = resolved.shortName
        }
    }
}

private struct TactileControlButtonStyle: ButtonStyle {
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

// MARK: - Previews

#Preview("Guard · Protected") {
    GuardView()
        .previewApp(.guard)
}

#Preview("Guard · Paused") {
    GuardView()
        .previewApp(.guardPaused)
}

#Preview("Guard · Attention") {
    GuardView()
        .previewApp(.guardAttention)
}

#Preview("Guard · AX3") {
    GuardView()
        .previewApp(.guard)
        .environment(\.dynamicTypeSize, .accessibility3)
}
