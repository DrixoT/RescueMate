import SwiftUI

/// Every design-system token and component in every state, composed over the live Eclipse.
/// Assumes `EclipseBackground` and `EclipseController` are installed at the app root.
struct DesignSystemGallery: View {
    @Environment(EclipseController.self) private var eclipse
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var selectedPreset: EclipsePreset = .guarding
    @State private var chargeProgress: Double = 0.65
    @State private var voiceLevel: Double = 0.55

    @State private var sosDemoMode: SOSDemoMode = .ready
    @State private var sosTriggeredCount = 0
    @State private var countdownSeconds = 42
    @State private var slideCancelled = false
    @State private var slideResetToken = 0

    @State private var nameField = "Maya Patel"
    @State private var phoneField = "555-01"
    @State private var emailField = ""
    @State private var noteField = "Carries epinephrine auto-injector"

    @State private var medicalTags = [
        "Asthma",
        "Type 1 diabetes",
        "Penicillin allergy",
        "Peanut allergy",
        "Epilepsy",
        "Pacemaker",
    ]
    @State private var selectedTags: Set<String> = ["Asthma", "Penicillin allergy"]

    /// The heart rate the Guard and Attention presets report as a live sensor reading.
    private static let demoHeartRate: Double = 72

    private static let alertingContacts: [(name: String, relationship: String, status: ContactAlertStatus)] = [
        ("Maya Patel", "Sister", .calling),
        ("David Chen", "Partner", .responded),
        ("Elena Morales", "Neighbor", .texted),
        ("Tomas Novak", "Friend", .queued),
        ("Nadia Okafor", "Colleague", .failed),
    ]

    private static let restingHeartSamples: [Double] = [
        69, 71, 70, 72, 74, 71, 70, 72, 73, 71, 72, 72,
    ]
    private static let elevatedHeartSamples: [Double] = [
        118, 124, 129, 134, 138, 141, 136, 144, 142,
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.hero) {
                heroStage
                statusSection
                emergencyControlsSection
                vitalsSection
                buttonsSection
                contactsAndReadinessSection
                inputsAndTagsSection
                surfacesSection
                colorTokensSection
                typographySection
                spacingAndRadiiSection
            }
            .padding(.horizontal, Spacing.gutter)
            .padding(.top, Spacing.xl)
            .padding(.bottom, Spacing.hero)
        }
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .top, spacing: 0) {
            eclipseControlDock
        }
        .onAppear {
            applyPreset(selectedPreset)
        }
        .onChange(of: chargeProgress) { _, newValue in
            if selectedPreset == .charging {
                eclipse.state = .charging(progress: newValue)
            }
        }
        .onChange(of: voiceLevel) { _, newValue in
            if selectedPreset == .voice {
                eclipse.state = .voice(level: newValue)
            }
        }
    }

    // MARK: - Floating Liquid Glass Eclipse Control Dock

    private var eclipseControlDock: some View {
        GlassEffectContainer(spacing: Spacing.s) {
            VStack(spacing: Spacing.m) {
                HStack(spacing: Spacing.m) {
                    Wordmark()
                    Spacer(minLength: Spacing.s)
                    Button {
                        Haptics.shared.selection()
                        eclipse.pulse()
                    } label: {
                        HStack(spacing: Spacing.xs) {
                            Image(systemName: "circle.dotted.and.circle")
                                .font(.caption.weight(.semibold))
                                .accessibilityHidden(true)
                            Text("Pulse")
                                .textStyle(.telemetry)
                        }
                        .foregroundStyle(Color.rm.textPrimary)
                        .padding(.horizontal, Spacing.m)
                        .frame(minHeight: Metrics.minHitTarget)
                        .background(Capsule(style: .continuous).fill(Color.rm.pinkSoft))
                        .overlay {
                            Capsule(style: .continuous)
                                .strokeBorder(Color.rm.pink, lineWidth: Stroke.hairline)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Trigger Eclipse shockwave pulse")
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Spacing.s) {
                        ForEach(EclipsePreset.allCases) { preset in
                            eclipsePresetChip(preset)
                        }
                    }
                }

                if selectedPreset == .charging {
                    liveParameterRow(
                        label: "Charge",
                        value: $chargeProgress,
                        tint: Color.rm.pink
                    )
                } else if selectedPreset == .voice {
                    liveParameterRow(
                        label: "Voice level",
                        value: $voiceLevel,
                        tint: Color.rm.ice
                    )
                }
            }
            .padding(Spacing.m)
            .glassSurface(cornerRadius: Radius.card)
        }
        .padding(.horizontal, Spacing.gutter)
        .padding(.top, Spacing.s)
        .padding(.bottom, Spacing.m)
        .background(alignment: .top) {
            EclipseScrim(placement: .top)
                .ignoresSafeArea(edges: .top)
        }
    }

    private func eclipsePresetChip(_ preset: EclipsePreset) -> some View {
        let isSelected = selectedPreset == preset
        return Button {
            Haptics.shared.selection()
            withAnimation(Motion.resolved(Motion.press, reduceMotion: reduceMotion)) {
                selectedPreset = preset
            }
            // Outside the chip's animation: the Eclipse morphs on its own springs. Applied on every tap, so
            // Countdown starts a fresh window even when it is already picked.
            applyPreset(preset)
        } label: {
            Text(preset.shortTitle)
                .textStyle(.telemetry)
                .foregroundStyle(isSelected ? Color.rm.textPrimary : Color.rm.textSecondary)
                .padding(.horizontal, Spacing.m)
                .frame(minHeight: Metrics.minHitTarget)
                .background {
                    Capsule(style: .continuous)
                        .fill(isSelected ? Color.rm.pinkSoft : Color.rm.neutralSoft)
                }
                .overlay {
                    Capsule(style: .continuous)
                        .strokeBorder(
                            isSelected ? Color.rm.pink : Color.rm.line,
                            lineWidth: isSelected ? Stroke.focus : Stroke.hairline
                        )
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Eclipse state \(preset.accessibilityTitle)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private func liveParameterRow(
        label: String,
        value: Binding<Double>,
        tint: Color
    ) -> some View {
        HStack(spacing: Spacing.m) {
            TelemetryLabel(label, color: tint)
            Slider(value: value, in: 0...1)
                .tint(tint)
                .accessibilityLabel(label)
            Text("\(Int((value.wrappedValue * 100).rounded()))%")
                .textStyle(.telemetry)
                .foregroundStyle(Color.rm.textSecondary)
        }
    }

    // MARK: - Hero Stage (SOSCore over the live Eclipse)

    private var heroStage: some View {
        VStack(spacing: Spacing.xxl) {
            VStack(alignment: .leading, spacing: Spacing.s) {
                TelemetryLabel("Design system", prefixed: true, color: Color.rm.textSecondary)
                Text("RescueMate")
                    .textStyle(.screenTitle)
                    .foregroundStyle(Color.rm.textPrimary)
                Text("Tokens, surfaces, and safety controls rendered over the live Metal Eclipse.")
                    .textStyle(.callout)
                    .foregroundStyle(Color.rm.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .eclipseScrim(.radial)

            SOSCore(
                isLoading: sosDemoMode == .loading,
                isDisabled: sosDemoMode == .disabled,
                onProgressChange: { progress in
                    if progress > 0 {
                        eclipse.state = .charging(progress: progress)
                    } else {
                        applyPreset(selectedPreset)
                    }
                },
                onTrigger: {
                    sosTriggeredCount += 1
                    select(.countdown)
                }
            )
            .frame(maxWidth: .infinity)

            RMFlowLayout(horizontalSpacing: Spacing.s, verticalSpacing: Spacing.s) {
                ForEach(SOSDemoMode.allCases) { mode in
                    let isSelected = sosDemoMode == mode
                    Button {
                        Haptics.shared.selection()
                        sosDemoMode = mode
                        if mode == .paused {
                            select(.paused)
                        } else if selectedPreset == .paused {
                            select(.guarding)
                        }
                    } label: {
                        Text(mode.label)
                            .textStyle(.telemetry)
                            .foregroundStyle(isSelected ? Color.rm.textPrimary : Color.rm.textSecondary)
                            .padding(.horizontal, Spacing.m)
                            .frame(minHeight: Metrics.minHitTarget)
                            .background {
                                Capsule(style: .continuous)
                                    .fill(isSelected ? Color.rm.pinkSoft : Color.rm.neutralSoft)
                            }
                            .overlay {
                                Capsule(style: .continuous)
                                    .strokeBorder(
                                        isSelected ? Color.rm.pink : Color.rm.line,
                                        lineWidth: isSelected ? Stroke.focus : Stroke.hairline
                                    )
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("SOS core state \(mode.label)")
                    .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
                }
            }

            if sosTriggeredCount > 0 {
                HStack(spacing: Spacing.m) {
                    StatusPill("Countdown started", tone: .pink, isLive: true)
                    QuietButton("Return to Guard") {
                        sosTriggeredCount = 0
                        sosDemoMode = .ready
                        select(.guarding)
                    }
                }
            }
        }
    }

    // MARK: - Status & Brand

    private var statusSection: some View {
        gallerySection("Status and identity") {
            VStack(alignment: .leading, spacing: Spacing.l) {
                Wordmark()
                RMFlowLayout(horizontalSpacing: Spacing.s, verticalSpacing: Spacing.s) {
                    StatusPill.protected
                    StatusPill.needsAttention
                    StatusPill.paused
                    StatusPill.offline
                    StatusPill.online
                    StatusPill.onDevice
                    StatusPill.alerting
                }
                RMFlowLayout(horizontalSpacing: Spacing.l, verticalSpacing: Spacing.s) {
                    TelemetryLabel("Live location", color: Color.rm.textSecondary)
                    TelemetryLabel("Sensor 72 bpm")
                    TelemetryLabel("Assistant speaking", color: Color.rm.ice, systemImage: "waveform")
                }
            }
        }
    }

    // MARK: - Emergency Controls

    private var emergencyControlsSection: some View {
        gallerySection("Emergency flow") {
            VStack(spacing: Spacing.l) {
                VStack(spacing: Spacing.l) {
                    TelemetryLabel(
                        countdownSeconds <= Metrics.countdownUrgentThreshold
                            ? "Final ten seconds"
                            : "Countdown numerals",
                        color: countdownSeconds <= Metrics.countdownUrgentThreshold
                            ? Color.rm.ember
                            : Color.rm.textTertiary
                    )

                    CountdownNumerals(
                        seconds: countdownSeconds,
                        announceMilestones: false
                    )

                    HStack(spacing: Spacing.s) {
                        SecondaryButton("Minus 1") {
                            countdownSeconds = max(0, countdownSeconds - 1)
                            Haptics.shared.countdownTick(
                                isFinalTen: countdownSeconds <= Metrics.countdownUrgentThreshold
                            )
                            eclipse.pulse()
                        }
                        SecondaryButton(countdownSeconds <= 10 ? "Set 42s" : "Set 08s") {
                            countdownSeconds = countdownSeconds <= 10 ? 42 : 8
                        }
                    }
                }
                .frame(maxWidth: .infinity)

                VStack(alignment: .leading, spacing: Spacing.m) {
                    SlideToCancel(
                        label: slideCancelled ? "Cancelled" : "Slide if you're OK",
                        onCancel: {
                            slideCancelled = true
                            select(.safeConfirmed)
                        }
                    )
                    .id(slideResetToken)

                    if slideCancelled {
                        QuietButton("Reset slide control") {
                            slideCancelled = false
                            slideResetToken += 1
                        }
                    }

                    SlideToCancel(
                        label: "Slide to tell your circle you're safe",
                        accessibilityActionLabel: "I'm safe",
                        onCancel: {}
                    )

                    SlideToCancel(
                        label: "Cancelling",
                        isLoading: true,
                        onCancel: {}
                    )

                    SlideToCancel(
                        label: "Unavailable",
                        isDisabled: true,
                        onCancel: {}
                    )
                }
            }
        }
    }

    // MARK: - Vitals & Live Trace

    private var vitalsSection: some View {
        let tileLayout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: Spacing.m))
            : AnyLayout(HStackLayout(alignment: .top, spacing: Spacing.m))

        return gallerySection("Vitals and live trace") {
            VStack(spacing: Spacing.m) {
                tileLayout {
                    VitalTile(
                        label: "Heart rate",
                        systemImage: "heart.fill",
                        value: "72",
                        unit: "bpm",
                        caption: "Steady",
                        traceSamples: Self.restingHeartSamples,
                        accentColor: Color.rm.textSecondary
                    )

                    VitalTile(
                        label: "Location",
                        systemImage: "location.fill",
                        value: "8",
                        unit: "m",
                        caption: "High accuracy",
                        accentColor: Color.rm.textSecondary,
                        action: {}
                    )
                }

                tileLayout {
                    VitalTile(
                        label: "Heart rate",
                        systemImage: "heart.slash",
                        value: nil,
                        emptyCaption: "No sensor"
                    )

                    VitalTile(
                        label: "Sensor sync",
                        systemImage: "waveform.path.ecg",
                        value: nil,
                        emptyCaption: "Connecting",
                        isLoading: true
                    )
                }

                GlassCard {
                    VStack(alignment: .leading, spacing: Spacing.m) {
                        TelemetryLabel("Heart trace states")
                        HeartTrace(samples: Self.restingHeartSamples)
                        HeartTrace(samples: Self.elevatedHeartSamples, tint: Color.rm.pink)
                        HeartTrace(samples: [])
                    }
                }
            }
        }
    }

    // MARK: - Buttons

    private var buttonsSection: some View {
        gallerySection("Buttons") {
            VStack(alignment: .leading, spacing: Spacing.l) {
                VStack(alignment: .leading, spacing: Spacing.m) {
                    TelemetryLabel("Primary")
                    PrimaryButton("Get protected") {}
                    PrimaryButton("Sending alert", isLoading: true) {}
                    PrimaryButton("Continue", isDisabled: true) {}
                }

                VStack(alignment: .leading, spacing: Spacing.m) {
                    TelemetryLabel("Secondary")
                    SecondaryButton("Alert now", systemImage: "bell.fill") {}
                    SecondaryButton("Dialing", isLoading: true) {}
                    SecondaryButton("Call 911", isDisabled: true) {}
                }

                VStack(alignment: .leading, spacing: Spacing.s) {
                    TelemetryLabel("Quiet")
                    RMFlowLayout(horizontalSpacing: Spacing.m, verticalSpacing: Spacing.s) {
                        QuietButton("Continue with email") {}
                        QuietButton("Loading", isLoading: true) {}
                        QuietButton("Disabled", isDisabled: true) {}
                    }
                }
            }
        }
    }

    // MARK: - Contacts, Readiness & Empty State

    private var contactsAndReadinessSection: some View {
        gallerySection("Circle and readiness") {
            VStack(spacing: Spacing.m) {
                TelemetryLabel("Contacts", color: Color.rm.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                GlassCard {
                    VStack(spacing: 0) {
                        ForEach(Array(Self.alertingContacts.enumerated()), id: \.offset) { index, contact in
                            ContactRow(
                                name: contact.name,
                                relationship: contact.relationship,
                                status: contact.status,
                                isEmbedded: true
                            )
                            .staggerReveal(index: index)
                            if index < Self.alertingContacts.count - 1 {
                                Divider()
                                    .overlay(Color.rm.line)
                            }
                        }
                    }
                }

                ContactRow(name: "Nadia Okafor", relationship: "Colleague", status: .failed)
                ContactRow(name: "Samir Haddad", relationship: "Brother", action: {})

                ReadinessRow(
                    title: "Location access is off",
                    detail: "Allow Always access so your circle receives your live position.",
                    actionLabel: "Allow",
                    systemImage: "location.slash.fill",
                    action: {}
                )

                ReadinessRow(
                    title: "Heart-rate sensor disconnected",
                    detail: "Reconnect your wearable to watch for unusual rates.",
                    actionLabel: "Connect",
                    systemImage: "heart.slash",
                    isLoading: true,
                    action: {}
                )

                EmptyState(
                    message: "Trusted contacts you add will be called in order during an alert.",
                    actionTitle: "Add a contact",
                    actionSystemImage: "person.badge.plus",
                    action: {}
                )
            }
        }
    }

    // MARK: - Inputs & TagPicker

    private var inputsAndTagsSection: some View {
        gallerySection("Inputs and medical tags") {
            VStack(spacing: Spacing.l) {
                Field(
                    label: "Full name",
                    text: $nameField,
                    placeholder: "Enter full name",
                    systemImage: "person"
                )

                Field(
                    label: "Mobile number",
                    text: $phoneField,
                    placeholder: "+1 (312) 847-1928",
                    error: "Enter a 10-digit mobile number with area code.",
                    systemImage: "phone",
                    keyboardType: .phonePad
                )

                Field(
                    label: "Email address",
                    text: $emailField,
                    placeholder: "maya@example.com",
                    helperText: "Used only for account recovery.",
                    isLoading: true
                )

                Field(
                    label: "Medical note",
                    text: $noteField,
                    placeholder: "Optional details",
                    isDisabled: true
                )

                TagPicker(
                    label: "Conditions and allergies",
                    tags: $medicalTags,
                    selectedTags: $selectedTags,
                    searchPlaceholder: "Search or add condition"
                )
            }
        }
    }

    // MARK: - Surfaces (one glass)

    private var surfacesSection: some View {
        gallerySection("Surfaces") {
            VStack(alignment: .leading, spacing: Spacing.l) {
                GlassCard {
                    surfaceNote(
                        "Glass card",
                        "Every raised surface is Liquid Glass tinted with ink, lit from its top-leading edge. No shadows."
                    )
                }

                GlassCard(edgeTint: Color.rm.amber) {
                    surfaceNote(
                        "State edge",
                        "A surface that carries a state rings its edge in that colour. Nothing else is tinted."
                    )
                }

                GlassCard(interactive: true) {
                    surfaceNote(
                        "Interactive glass",
                        "For a tile or row that is pressed: the glass answers the finger."
                    )
                }

                HStack(spacing: Spacing.s) {
                    Text("Glass capsule")
                        .textStyle(.telemetry)
                        .foregroundStyle(Color.rm.textPrimary)
                        .padding(.horizontal, Spacing.m)
                        .frame(minHeight: Metrics.minHitTarget)
                        .glassCapsule()
                    Text("Amber edge")
                        .textStyle(.telemetry)
                        .foregroundStyle(Color.rm.textPrimary)
                        .padding(.horizontal, Spacing.m)
                        .frame(minHeight: Metrics.minHitTarget)
                        .glassCapsule(edgeTint: Color.rm.amber)
                }
            }
        }
    }

    private func surfaceNote(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            TelemetryLabel(title)
            Text(detail)
                .textStyle(.callout)
                .foregroundStyle(Color.rm.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Color Tokens

    private var colorTokensSection: some View {
        gallerySection("Color tokens") {
            VStack(spacing: Spacing.m) {
                swatchGroup(
                    title: "Surfaces and lines",
                    swatches: [
                        ("void", "#000000", Color.rm.void),
                        ("ink", "#0C060C", Color.rm.ink),
                        ("line", "White 8%", Color.rm.line),
                        ("lineStrong", "White 16%", Color.rm.lineStrong),
                        ("edgeLight", "White 22%", Color.rm.edgeLight),
                    ]
                )
                swatchGroup(
                    title: "Brand and emergency",
                    swatches: [
                        ("pink", "#FF005C", Color.rm.pink),
                        ("pinkHot", "#FF4B8B", Color.rm.pinkHot),
                        ("pinkAction", "#E60053", Color.rm.pinkAction),
                        ("pinkActionDeep", "#C70048", Color.rm.pinkActionDeep),
                        ("ember", "#FF9EC7", Color.rm.ember),
                        ("pinkSoft", "Pink 16%", Color.rm.pinkSoft),
                        ("violet", "#52056B", Color.rm.violet),
                    ]
                )
                swatchGroup(
                    title: "Semantic and type",
                    swatches: [
                        ("signal", "#00FF9D", Color.rm.signal),
                        ("amber", "#FFB020", Color.rm.amber),
                        ("ice", "#00F3FF", Color.rm.ice),
                        ("textPrimary", "#FFFFFF", Color.rm.textPrimary),
                        ("textSecondary", "#B0B0B0", Color.rm.textSecondary),
                        ("textTertiary", "#8A858D", Color.rm.textTertiary),
                    ]
                )
            }
        }
    }

    private func swatchGroup(
        title: String,
        swatches: [(name: String, spec: String, color: Color)]
    ) -> some View {
        GlassCard {
            VStack(alignment: .leading, spacing: Spacing.m) {
                TelemetryLabel(title)
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: Spacing.m),
                        GridItem(.flexible(), spacing: Spacing.m),
                    ],
                    spacing: Spacing.m
                ) {
                    ForEach(swatches, id: \.name) { item in
                        VStack(alignment: .leading, spacing: Spacing.xs) {
                            RoundedRectangle(
                                cornerRadius: Radius.concentric(outer: Radius.card, padding: Spacing.m),
                                style: .continuous
                            )
                            .fill(item.color)
                            .frame(height: Metrics.swatchHeight)
                            .overlay {
                                RoundedRectangle(
                                    cornerRadius: Radius.concentric(outer: Radius.card, padding: Spacing.m),
                                    style: .continuous
                                )
                                .strokeBorder(Color.rm.lineStrong, lineWidth: Stroke.hairline)
                            }

                            Text(item.name)
                                .textStyle(.footnote)
                                .foregroundStyle(Color.rm.textPrimary)
                            Text(item.spec)
                                .textStyle(.telemetry)
                                .foregroundStyle(Color.rm.textTertiary)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Typography Specimen

    private var typographySection: some View {
        gallerySection("Typography") {
            GlassCard {
                VStack(alignment: .leading, spacing: Spacing.l) {
                    typeSpecimen("wordmark", spec: "Orbitron 700, 17 pt, +3, fixed") {
                        Text("RESCUEMATE").textStyle(.wordmark)
                    }
                    typeSpecimen("countdown", spec: "SF Pro Expanded heavy, 112 pt, mono digits, fixed") {
                        Text("60").textStyle(.countdown)
                    }
                    typeSpecimen("heroNumber", spec: "SF Pro Expanded bold, 44 pt, mono digits") {
                        Text("72").textStyle(.heroNumber)
                    }
                    typeSpecimen("screenTitle", spec: "SF Pro Expanded 600, 28 pt, -0.4") {
                        Text("When seconds matter").textStyle(.screenTitle)
                    }
                    typeSpecimen("sectionTitle", spec: "SF Pro 600, 20 pt") {
                        Text("Your circle").textStyle(.sectionTitle)
                    }
                    typeSpecimen("headline", spec: "SF Pro 600, 17 pt") {
                        Text("Alerting your circle").textStyle(.headline)
                    }
                    typeSpecimen("body", spec: "SF Pro 400, 17 pt") {
                        Text("We will call Maya first, then text everyone your location.").textStyle(.body)
                    }
                    typeSpecimen("callout", spec: "SF Pro 400, 16 pt") {
                        Text("Location updates while the alert stays active.").textStyle(.callout)
                    }
                    typeSpecimen("footnote", spec: "SF Pro 400, 13 pt") {
                        Text("Shared only during an active emergency.").textStyle(.footnote)
                    }
                    typeSpecimen("telemetry", spec: "SF Mono 500, 11 pt, uppercase, +2.2") {
                        Text("Protected").textStyle(.telemetry)
                    }
                    typeSpecimen("telemetryLarge", spec: "SF Mono 500, 13 pt, uppercase, +2.8") {
                        Text("Live location").textStyle(.telemetryLarge)
                    }
                }
            }
        }
    }

    private func typeSpecimen<Sample: View>(
        _ name: String,
        spec: String,
        @ViewBuilder sample: () -> Sample
    ) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            sample()
                .foregroundStyle(Color.rm.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Text("\(name)  \(spec)")
                .textStyle(.telemetry)
                .foregroundStyle(Color.rm.textTertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Spacing & Radii

    private var spacingAndRadiiSection: some View {
        gallerySection("Spacing and shape") {
            GlassCard {
                VStack(alignment: .leading, spacing: Spacing.m) {
                    TelemetryLabel("4 pt grid")
                    spacingRow("xs", value: Spacing.xs)
                    spacingRow("s", value: Spacing.s)
                    spacingRow("m", value: Spacing.m)
                    spacingRow("l", value: Spacing.l)
                    spacingRow("xl", value: Spacing.xl)
                    spacingRow("xxl", value: Spacing.xxl)
                    spacingRow("section", value: Spacing.section)
                    spacingRow("hero", value: Spacing.hero)

                    Divider()
                        .overlay(Color.rm.line)
                        .padding(.vertical, Spacing.s)

                    TelemetryLabel("Corner radii")
                    HStack(spacing: Spacing.m) {
                        radiusSample("card 22", radius: Radius.card)
                        radiusSample("control 14", radius: Radius.control)
                        radiusSample("chip 999", radius: Radius.chip)
                    }
                }
            }
        }
    }

    private func spacingRow(_ name: String, value: CGFloat) -> some View {
        HStack(spacing: Spacing.m) {
            Text("\(name) \(Int(value))")
                .textStyle(.telemetry)
                .foregroundStyle(Color.rm.textSecondary)
                .frame(width: Metrics.sosShieldSize * 1.8, alignment: .leading)

            RoundedRectangle(cornerRadius: Spacing.xs, style: .continuous)
                .fill(Color.rm.pinkSoft)
                .overlay {
                    RoundedRectangle(cornerRadius: Spacing.xs, style: .continuous)
                        .strokeBorder(Color.rm.pink, lineWidth: Stroke.hairline)
                }
                .frame(width: value * 3, height: Spacing.m)
        }
    }

    private func radiusSample(_ title: String, radius: CGFloat) -> some View {
        VStack(spacing: Spacing.xs) {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(Color.rm.neutralSoft)
                .overlay {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(Color.rm.lineStrong, lineWidth: Stroke.hairline)
                }
                .frame(height: Metrics.swatchHeight)
            Text(title)
                .textStyle(.telemetry)
                .foregroundStyle(Color.rm.textTertiary)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Helpers

    private func gallerySection<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            Text(title)
                .textStyle(.sectionTitle)
                .foregroundStyle(Color.rm.textPrimary)
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }

    /// Picks a preset and shows it, even when it is already picked: Countdown starts a fresh window each time.
    private func select(_ preset: EclipsePreset) {
        selectedPreset = preset
        applyPreset(preset)
    }

    private func applyPreset(_ preset: EclipsePreset) {
        switch preset {
        case .horizon:
            eclipse.state = .horizon
        case .guarding:
            eclipse.state = .guarding(heartRate: Self.demoHeartRate)
        case .guardingNoSensor:
            eclipse.state = .guarding(heartRate: nil)
        case .attention:
            eclipse.state = .attention(heartRate: Self.demoHeartRate)
        case .attentionNoSensor:
            eclipse.state = .attention(heartRate: nil)
        case .paused:
            eclipse.state = .paused
        case .charging:
            eclipse.state = .charging(progress: chargeProgress)
        case .countdown:
            let start = Date.now
            eclipse.state = .countdown(start: start, deadline: start.addingTimeInterval(10))
        case .alerting:
            eclipse.state = .alerting
        case .safeConfirmed:
            eclipse.state = .safe(confirmed: true)
        case .safeUnconfirmed:
            eclipse.state = .safe(confirmed: false)
        case .voice:
            eclipse.state = .voice(level: voiceLevel)
        case .ambient:
            eclipse.state = .ambient
        }
    }
}

private enum SOSDemoMode: String, CaseIterable, Identifiable {
    case ready
    case paused
    case loading
    case disabled

    var id: String { rawValue }

    var label: String {
        switch self {
        case .ready: "Ready"
        case .paused: "Paused"
        case .loading: "Loading"
        case .disabled: "Disabled"
        }
    }
}

private enum EclipsePreset: String, CaseIterable, Identifiable {
    case horizon
    case guarding
    case guardingNoSensor
    case attention
    case attentionNoSensor
    case paused
    case charging
    case countdown
    case alerting
    case safeConfirmed
    case safeUnconfirmed
    case voice
    case ambient

    var id: String { rawValue }

    var shortTitle: String {
        switch self {
        case .horizon: "Horizon"
        case .guarding: "Guard 72 bpm"
        case .guardingNoSensor: "Guard no sensor"
        case .attention: "Attention 72 bpm"
        case .attentionNoSensor: "Attention no sensor"
        case .paused: "Paused"
        case .charging: "Charge"
        case .countdown: "Count 10 s"
        case .alerting: "Alert"
        case .safeConfirmed: "Safe confirmed"
        case .safeUnconfirmed: "Safe pending"
        case .voice: "Voice"
        case .ambient: "Ambient"
        }
    }

    var accessibilityTitle: String {
        switch self {
        case .horizon: "Horizon"
        case .guarding: "Guarding, sensor at 72 beats per minute"
        case .guardingNoSensor: "Guarding, no heart-rate sensor"
        case .attention: "Needs attention, sensor at 72 beats per minute"
        case .attentionNoSensor: "Needs attention, no heart-rate sensor"
        case .paused: "Paused"
        case .charging: "Charging"
        case .countdown: "Countdown, a fresh 10 seconds"
        case .alerting: "Alerting"
        case .safeConfirmed: "Safe, confirmed"
        case .safeUnconfirmed: "Safe, not yet confirmed"
        case .voice: "Voice"
        case .ambient: "Ambient"
        }
    }
}

#Preview("DesignSystemGallery") {
    struct PreviewHost: View {
        @State private var eclipse = EclipseController()

        var body: some View {
            ZStack {
                EclipseBackground()
                DesignSystemGallery()
            }
            .environment(eclipse)
            .preferredColorScheme(.dark)
        }
    }
    return PreviewHost()
}
