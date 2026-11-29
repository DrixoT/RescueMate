import MapKit
import RescueMateCore
import SwiftUI
import UIKit

/// Full-screen incoming emergency alert for a contact who has RescueMate (DESIGN.md §7.7).
/// Shows who needs help, what happened and when, a map built strictly from validated numeric
/// coordinates, and direct Call and Directions actions. Nothing from the payload is ever parsed as a URL.
struct IncomingAlertView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let alert: IncomingAlert

    @State private var placeLine: String?
    @State private var cameraPosition: MapCameraPosition = .automatic
    @State private var hasAnnounced = false

    private var senderDisplayName: String {
        let trimmed = alert.senderName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Someone in your circle" : trimmed
    }

    private var senderFirstName: String {
        let trimmed = alert.senderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "them" }
        return EmergencyHelpers.firstName(of: trimmed)
    }

    private var senderInitials: String {
        let parts = senderDisplayName.split(whereSeparator: \.isWhitespace).prefix(2)
        let letters = parts.compactMap(\.first).map(String.init).joined()
        return letters.isEmpty ? "?" : letters.uppercased()
    }

    /// Only finite, in-range, non-sentinel coordinates are ever rendered or opened in Maps.
    private var validatedCoordinate: Coordinate? {
        guard let loc = alert.location, loc.isValidLocation else { return nil }
        return loc
    }

    /// Resolves a vetted E.164 phone number from the user's saved circle when available.
    private var vettedPhoneURL: URL? {
        let target = alert.senderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return nil }
        guard let contact = model.data.contacts.first(where: {
            $0.name.trimmingCharacters(in: .whitespacesAndNewlines)
                .caseInsensitiveCompare(target) == .orderedSame
        }) else {
            return nil
        }
        guard let normalized = try? Validation.phone(contact.phone) else { return nil }
        return EmergencyHelpers.phoneURL(for: normalized)
    }

    var body: some View {
        GeometryReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: Spacing.xl) {
                    topBar
                    headerSection
                    mapSection
                    medicalSection
                }
                .animation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion), value: alert.medical)
                .padding(.horizontal, Spacing.gutter)
                .padding(.top, EmergencyHelpers.alertingContentTop(in: proxy))
                .padding(.bottom, Spacing.section)
            }
            .scrollContentBackground(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .fadesBelowAlertingRim(contentTop: EmergencyHelpers.alertingContentTop(in: proxy))
            .safeAreaInset(edge: .bottom, spacing: 0) {
                bottomBar
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .eclipse(.alerting)
        .onAppear {
            configureCamera()
            if !hasAnnounced {
                hasAnnounced = true
                Haptics.shared.sosTriggered()
                UIAccessibility.post(
                    notification: .announcement,
                    argument: "\(senderDisplayName) needs help. \(alert.kind.incomingReason)."
                )
            }
        }
        .task(id: alert.location) {
            await resolveLocationName()
        }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack(spacing: Spacing.m) {
            StatusPill(
                "Emergency alert",
                tone: .pink,
                systemImage: "bell.and.waves.left.and.right.fill",
                isLive: true
            )

            Spacer(minLength: Spacing.s)

            QuietButton("Close") {
                Haptics.shared.selection()
                model.incomingAlert = nil
            }
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            Text("\(senderDisplayName) needs help")
                .textStyle(.screenTitle)
                .foregroundStyle(Color.rm.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            TimelineView(.periodic(from: alert.receivedAt, by: 30)) { context in
                let relative = relativeTimeText(from: alert.receivedAt, now: context.date)
                let clockTime = alert.receivedAt.formatted(date: .omitted, time: .shortened)

                HStack(spacing: Spacing.s) {
                    Image(systemName: alert.kind.systemImage)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Color.rm.ember)
                        .accessibilityHidden(true)

                    Text("\(alert.kind.incomingReason) · \(relative) (\(clockTime))")
                        .textStyle(.callout)
                        .foregroundStyle(Color.rm.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .eclipseScrim(.radial)
    }

    // MARK: - Map & Position Card

    @ViewBuilder
    private var mapSection: some View {
        if let coordinate = validatedCoordinate {
            let mapCorner = Radius.concentric(outer: Radius.card, padding: Spacing.s)

            GlassCard(padding: Spacing.s, borderColor: contrast == .increased ? Color.rm.lineHighContrast : Color.rm.lineStrong) {
                VStack(alignment: .leading, spacing: Spacing.m) {
                    Map(position: $cameraPosition, interactionModes: [.pan, .zoom]) {
                        Annotation(senderDisplayName, coordinate: coordinate.clCoordinate) {
                            senderMapPin
                        }
                    }
                    .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
                    .frame(height: Metrics.incomingMapHeight)
                    .clipShape(RoundedRectangle(cornerRadius: mapCorner, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: mapCorner, style: .continuous)
                            .strokeBorder(Color.rm.line, lineWidth: Stroke.hairline)
                            .allowsHitTesting(false)
                    }
                    .accessibilityLabel("Map showing \(senderDisplayName)'s location")

                    HStack(alignment: .top, spacing: Spacing.m) {
                        ZStack {
                            Circle()
                                .fill(Color.rm.pinkSoft)
                            Image(systemName: "location.fill")
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(Color.rm.pink)
                        }
                        .frame(width: Metrics.avatarSize, height: Metrics.avatarSize)
                        .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: Spacing.xs) {
                            Text(placeLine ?? coordinate.formattedCoordinates)
                                .textStyle(.headline)
                                .foregroundStyle(Color.rm.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)

                            Text(
                                placeLine == nil
                                    ? coordinate.formattedAccuracy
                                    : "\(coordinate.formattedAccuracy) · \(coordinate.formattedCoordinates)"
                            )
                            .textStyle(.footnote)
                            .foregroundStyle(Color.rm.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.horizontal, Spacing.s)
                    .padding(.bottom, Spacing.s)
                    .accessibilityElement(children: .combine)
                }
            }
        } else {
            GlassCard(
                padding: Spacing.l,
                borderColor: contrast == .increased
                    ? Color.rm.amber
                    : Color.rm.amber.opacity(Metrics.wordmarkInnerGlowOpacity)
            ) {
                HStack(alignment: .top, spacing: Spacing.m) {
                    ZStack {
                        Circle()
                            .fill(Color.rm.amberSoft)
                        Image(systemName: "location.slash.fill")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(Color.rm.amber)
                    }
                    .frame(width: Metrics.avatarSize, height: Metrics.avatarSize)
                    .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        Text("Location unavailable")
                            .textStyle(.headline)
                            .foregroundStyle(Color.rm.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("No verified location was included with this alert.")
                            .textStyle(.footnote)
                            .foregroundStyle(Color.rm.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    // MARK: - Medical ID

    /// What the sender chose to share, for the person beside them. Absent until it arrives, and when there is
    /// none. Allergies come before medications: they decide what must not be given.
    @ViewBuilder
    private var medicalSection: some View {
        if let medical = alert.medical {
            VStack(alignment: .leading, spacing: Spacing.m) {
                GlassCard(padding: Spacing.xl) {
                    VStack(alignment: .leading, spacing: Spacing.l) {
                        MedicalIDCard.eyebrow
                        if let bloodType = medical.bloodType {
                            BloodReading(value: bloodType)
                        }
                        ForEach([MedicalKind.condition, .allergy, .medication], id: \.self) { kind in
                            let values = Self.values(kind, in: medical)
                            if !values.isEmpty {
                                VStack(alignment: .leading, spacing: Spacing.s) {
                                    TelemetryLabel(kind.pluralName)
                                    RMFlowLayout {
                                        ForEach(values.indices, id: \.self) { index in
                                            MedicalChip(text: values[index], systemImage: kind.systemImage)
                                        }
                                    }
                                }
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(kind.pluralName)
                                .accessibilityValue(values.formatted(.list(type: .and)))
                            }
                        }
                    }
                }

                Text("Shared by \(senderFirstName) for this alert.")
                    .textStyle(.footnote)
                    .foregroundStyle(Color.rm.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Spacing.s)
            }
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: Motion.staggerRise)))
        }
    }

    private static func values(_ kind: MedicalKind, in medical: IncomingMedical) -> [String] {
        switch kind {
        case .condition: medical.conditions
        case .allergy: medical.allergies
        case .medication: medical.medications
        }
    }

    private var senderMapPin: some View {
        ZStack {
            Circle()
                .fill(Color.rm.pinkSoft)
                .frame(width: Metrics.avatarSize + Spacing.m, height: Metrics.avatarSize + Spacing.m)
            Circle()
                .fill(Color.rm.pink)
                .frame(width: Metrics.avatarSize - Spacing.s, height: Metrics.avatarSize - Spacing.s)
                .overlay {
                    Circle()
                        .strokeBorder(Color.rm.ember, lineWidth: Stroke.focus)
                }
            Text(senderInitials)
                .textStyle(.telemetry)
                .foregroundStyle(Color.rm.textPrimary)
        }
        .accessibilityHidden(true)
    }

    // MARK: - Bottom Bar

    private var bottomBar: some View {
        VStack(spacing: Spacing.m) {
            PrimaryButton(
                "Call \(senderFirstName)",
                systemImage: "phone.fill",
                isDisabled: vettedPhoneURL == nil
            ) {
                Haptics.shared.selection()
                if let url = vettedPhoneURL {
                    openURL(url)
                }
            }

            SecondaryButton(
                "Directions",
                systemImage: "map.fill",
                isDisabled: validatedCoordinate == nil
            ) {
                Haptics.shared.selection()
                validatedCoordinate?.openDirectionsInMaps(destinationName: senderDisplayName)
            }

            if vettedPhoneURL == nil {
                VStack(spacing: Spacing.xs) {
                    Text("No phone number on file for \(senderFirstName).")
                        .textStyle(.footnote)
                        .foregroundStyle(Color.rm.textTertiary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)

                    QuietButton("Call \(model.emergencyNumber)", systemImage: "phone") {
                        Haptics.shared.selection()
                        if let url = EmergencyHelpers.phoneURL(for: model.emergencyNumber) {
                            openURL(url)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, Spacing.gutter)
        .padding(.top, Spacing.xl)
        .padding(.bottom, Spacing.l)
        .background(alignment: .bottom) {
            BottomFade()
                .ignoresSafeArea(edges: .bottom)
        }
    }

    // MARK: - Helpers

    private func configureCamera() {
        guard let coordinate = validatedCoordinate else { return }
        let region = MKCoordinateRegion(
            center: coordinate.clCoordinate,
            span: MKCoordinateSpan(latitudeDelta: 0.006, longitudeDelta: 0.006)
        )
        cameraPosition = .region(region)
    }

    private func resolveLocationName() async {
        guard let coordinate = validatedCoordinate else {
            placeLine = nil
            return
        }
        if let cached = PlaceNameCache.shared.cachedPlace(for: coordinate) {
            placeLine = Self.addressLine(cached.fullLine, city: cached.shortName)
            return
        }
        if let resolved = await PlaceNameCache.shared.resolve(for: coordinate) {
            placeLine = Self.addressLine(resolved.fullLine, city: resolved.shortName)
        }
    }

    /// "Coit Tower, 1 Telegraph Hill Blvd, San Francisco": the geocoder's line ends at the city (no state or
    /// postal code), and keeps the country only when it is not the viewer's own.
    static func addressLine(_ line: String, city: String, viewerRegion: Locale.Region? = Locale.current.region)
        -> String {
        func name(_ region: Locale.Region) -> String? {
            Locale.current.localizedString(forRegionCode: region.identifier)
        }
        var parts = line.components(separatedBy: ", ")
        let country = parts.count > 1 && Locale.Region.isoRegions.contains { name($0) == parts.last }
            ? parts.removeLast() : nil
        if let index = parts.lastIndex(where: { $0.localizedStandardContains(city) }) {
            parts = Array(parts[...index])
            parts[index] = city
        }
        if let country, country != viewerRegion.flatMap(name) {
            parts.append(country)
        }
        return parts.joined(separator: ", ")
    }

    private func relativeTimeText(from date: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 45 {
            return "Just now"
        }
        let minutes = seconds / 60
        if minutes < 60 {
            return "\(minutes) min ago"
        }
        let hours = minutes / 60
        return "\(hours) hr ago"
    }
}

// MARK: - Previews

#Preview("Incoming Alert · Live") {
    IncomingAlertView(alert: PreviewPersona.incomingAlert())
        .previewApp(.incoming)
}

#Preview("Incoming Alert · No Location") {
    IncomingAlertView(
        alert: IncomingAlert(
            id: "preview-no-loc",
            senderName: "Maya Rivera",
            kind: .manualSOS,
            location: nil,
            receivedAt: .now.addingTimeInterval(-120)
        )
    )
    .previewApp(.incoming)
}

#Preview("Incoming Alert · AX3") {
    IncomingAlertView(alert: PreviewPersona.incomingAlert())
        .previewApp(.incoming)
        .environment(\.dynamicTypeSize, .accessibility3)
}
