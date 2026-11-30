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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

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

    /// The call-back number, only from the contact linked to the sender's verified account (added by scanning
    /// their RescueMate code). Never matched by name: two contacts can share one.
    private var vettedPhoneURL: URL? {
        guard let contact = model.data.contacts.first(where: { $0.linkedUID == alert.ownerUID }) else {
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
                    if dynamicTypeSize.isAccessibilitySize { directionsButton }
                    medicalSection
                }
                .animation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion), value: alert.medical)
                .padding(.horizontal, Spacing.gutter)
                .padding(.top, EmergencyHelpers.alertingContentTop(in: proxy, compact: dynamicTypeSize.isAccessibilitySize))
                .padding(.bottom, Spacing.section)
            }
            .scrollContentBackground(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .fadesBelowAlertingRim(contentTop: EmergencyHelpers.alertingContentTop(in: proxy, compact: dynamicTypeSize.isAccessibilitySize), topSafe: proxy.safeAreaInsets.top)
            .pinnedBottomBar {
                bottomBar
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Once they are safe the sky stands down with them.
        // At accessibility sizes it takes the calm sky too, so the address and Directions are in view at once.
        .eclipse(alert.isResolved || dynamicTypeSize.isAccessibilitySize ? .ambient : .alerting)
        .onChange(of: alert.isResolved) { _, isResolved in
            guard isResolved else { return }
            announceSafe()
        }
        .onAppear {
            configureCamera()
            if !hasAnnounced {
                hasAnnounced = true
                // Opened after they marked themselves safe: say that, the way the live change says it, never
                // "needs help".
                if alert.isResolved {
                    announceSafe()
                } else {
                    Haptics.shared.sosTriggered()
                    UIAccessibility.post(
                        notification: .announcement,
                        argument: "\(senderDisplayName) needs help. \(alert.kind.incomingReason)."
                    )
                }
            }
        }
        // The pin follows them as they move (the watch only changes the location for a new fix).
        .onChange(of: alert.location) { configureCamera() }
        .task(id: alert.location) {
            await resolveLocationName()
        }
    }

    /// The one resolved-state feedback, on opening an already-safe alert and on the live change to safe.
    private func announceSafe() {
        Haptics.shared.cancelled()
        UIAccessibility.post(notification: .announcement, argument: "\(senderDisplayName) marked themselves safe.")
    }

    // MARK: - Top Bar

    /// The pill, the emergency call (while they still need help) and Close on one line where they fit whole;
    /// at larger sizes the call and Close share a line above the pill, so nothing is squeezed or wrapped.
    private var topBar: some View {
        // Only a state the server is still confirming is shown as live; otherwise it is the last one known.
        let pill = alert.isResolved
            ? StatusPill("Marked safe", tone: .signal, systemImage: "checkmark.circle.fill")
            : alert.isLive
                ? StatusPill("Emergency alert", tone: .pink, systemImage: "bell.and.waves.left.and.right.fill",
                             isLive: true)
                : StatusPill("Not updating", tone: .amber, systemImage: "wifi.slash")
        let close = QuietButton("Close") {
            Haptics.shared.selection()
            model.incomingAlert = nil
        }
        .fixedSize()

        // If they don't pick up, the next step is the emergency number: it is one tap away here too.
        let call = alert.isResolved ? nil : EmergencyCallButton(number: model.emergencyNumber)

        // The last branch always fits (ViewThatFits falls back to it whatever its width): the call on its own
        // full-width line, then the pill with Close as an icon button. Nothing in it has a fixed width, so the
        // top bar can never widen the column past the screen.
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: Spacing.m) {
                pill.fixedSize()
                Spacer(minLength: Spacing.s)
                call
                close
            }
            VStack(alignment: .leading, spacing: Spacing.s) {
                HStack(spacing: Spacing.m) {
                    call
                    Spacer(minLength: Spacing.s)
                    close
                }
                pill.fixedSize()
            }
            VStack(alignment: .leading, spacing: Spacing.s) {
                if !alert.isResolved {
                    EmergencyCallButton(number: model.emergencyNumber, fillsWidth: true)
                }
                HStack(spacing: Spacing.m) {
                    pill
                    Spacer(minLength: 0)
                    closeIcon
                }
            }
        }
    }

    /// Close as a 44 pt icon, for the top bar's narrowest form.
    private var closeIcon: some View {
        Button {
            Haptics.shared.selection()
            model.incomingAlert = nil
        } label: {
            Image(systemName: "xmark")
                .font(.body.weight(.semibold))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(Color.rm.textSecondary)
                .frame(width: Metrics.minHitTarget, height: Metrics.minHitTarget)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close")
    }

    // MARK: - Header

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            Text(alert.isResolved ? "\(senderDisplayName) is safe" : "\(senderDisplayName) needs help")
                .textStyle(.screenTitle)
                .foregroundStyle(Color.rm.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            TimelineView(.periodic(from: alert.alertedAt, by: 30)) { context in
                let relative = relativeTimeText(from: alert.alertedAt, now: context.date)
                let clockTime = alert.alertedAt.formatted(date: .omitted, time: .shortened)

                HStack(spacing: Spacing.s) {
                    Image(systemName: alert.isResolved ? "checkmark.circle.fill" : alert.kind.systemImage)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(alert.isResolved ? Color.rm.signal : Color.rm.textSecondary)
                        .accessibilityHidden(true)

                    // At accessibility sizes the clock time leaves the line (VoiceOver still reads it), so the
                    // address's first line has the room.
                    let full = "\(alert.kind.incomingReason) · \(relative) (\(clockTime))"
                    Text(alert.isResolved
                         ? "They marked themselves safe."
                         : (dynamicTypeSize.isAccessibilitySize ? "\(alert.kind.incomingReason) · \(relative)" : full))
                        .textStyle(.callout)
                        .foregroundStyle(Color.rm.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(alert.isResolved ? "They marked themselves safe." : full)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .eclipseScrim(.radial)
    }

    // MARK: - Map & Position Card

    /// At accessibility sizes the map preview is left out (Directions opens Maps), so the address and the
    /// Medical ID come first.
    @ViewBuilder
    private var mapSection: some View {
        if let coordinate = validatedCoordinate, dynamicTypeSize.isAccessibilitySize {
            GlassCard(padding: Spacing.l) {
                addressRow(coordinate)
            }
        } else if let coordinate = validatedCoordinate {
            let mapCorner = Radius.concentric(outer: Radius.card, padding: Spacing.s)

            GlassCard(padding: Spacing.s) {
                VStack(alignment: .leading, spacing: Spacing.m) {
                    Map(position: $cameraPosition, interactionModes: [.pan, .zoom]) {
                        Annotation(senderDisplayName, coordinate: coordinate.clCoordinate) {
                            senderMapPin
                        }
                    }
                    .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
                    // The map gives room to the Medical ID so both are in view above the pinned actions.
                    .frame(height: alert.medical == nil ? Metrics.incomingMapHeight : Metrics.incomingMapCompactHeight)
                    .clipShape(RoundedRectangle(cornerRadius: mapCorner, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: mapCorner, style: .continuous)
                            .strokeBorder(Color.rm.line, lineWidth: Stroke.hairline)
                            .allowsHitTesting(false)
                    }
                    .accessibilityLabel("Map showing \(senderDisplayName)'s location")

                    addressRow(coordinate)
                        .padding(.horizontal, Spacing.s)
                        .padding(.bottom, Spacing.s)
                }
            }
        } else {
            GlassCard(
                padding: Spacing.l,
                edgeTint: Color.rm.amber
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

    private func addressRow(_ coordinate: Coordinate) -> some View {
        HStack(alignment: .top, spacing: Spacing.m) {
            // Neutral: pink is spent once here, on Call.
            ZStack {
                Circle()
                    .fill(Color.rm.neutralSoft)
                Image(systemName: "location.fill")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Color.rm.textSecondary)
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
        .accessibilityElement(children: .combine)
    }

    // MARK: - Medical ID

    /// What the sender chose to share, for the person beside them. Absent until it arrives, and when there is
    /// none. Allergies come before medications: they decide what must not be given.
    @ViewBuilder
    private var medicalSection: some View {
        if let medical = alert.medical {
            let isStacked = dynamicTypeSize.isAccessibilitySize
            VStack(alignment: .leading, spacing: Spacing.m) {
                GlassCard(padding: Spacing.l) {
                    VStack(alignment: .leading, spacing: Spacing.m) {
                        let header = isStacked
                            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Spacing.s))
                            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Spacing.s))
                        header {
                            MedicalIDCard.eyebrow
                            if !isStacked { Spacer(minLength: Spacing.s) }
                            if let bloodType = medical.bloodType {
                                HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                                    TelemetryLabel("Blood")
                                    Text(bloodType)
                                        .textStyle(.sectionTitle)
                                        .foregroundStyle(Color.rm.textPrimary)
                                }
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel("Blood type")
                                .accessibilityValue(BloodReading.spoken(bloodType))
                            }
                        }
                        // One line per kind, the label beside its values, so nothing waits behind a scroll.
                        let kinds = [MedicalKind.condition, .allergy, .medication]
                            .filter { !Self.values($0, in: medical).isEmpty }
                        if isStacked {
                            ForEach(kinds, id: \.self) { kind in
                                VStack(alignment: .leading, spacing: Spacing.xs) { medicalLine(kind, in: medical) }
                                    .accessibilityElement(children: .combine)
                            }
                        } else {
                            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Spacing.l,
                                 verticalSpacing: Spacing.s) {
                                ForEach(kinds, id: \.self) { kind in
                                    GridRow { medicalLine(kind, in: medical) }
                                        .accessibilityElement(children: .combine)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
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

    @ViewBuilder
    private func medicalLine(_ kind: MedicalKind, in medical: IncomingMedical) -> some View {
        TelemetryLabel(kind.pluralName)
        Text(Self.values(kind, in: medical).joined(separator: ", "))
            .textStyle(.headline)
            .foregroundStyle(Color.rm.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private static func values(_ kind: MedicalKind, in medical: IncomingMedical) -> [String] {
        switch kind {
        case .condition: medical.conditions
        case .allergy: medical.allergies
        case .medication: medical.medications
        }
    }

    /// Pink while they need help; green once they are safe, with the pill.
    private var senderMapPin: some View {
        let safe = alert.isResolved
        return ZStack {
            Circle()
                .fill(safe ? Color.rm.signalSoft : Color.rm.pinkSoft)
                .frame(width: Metrics.avatarSize + Spacing.m, height: Metrics.avatarSize + Spacing.m)
            Circle()
                .fill(safe ? Color.rm.signal : Color.rm.pink)
                .frame(width: Metrics.avatarSize - Spacing.s, height: Metrics.avatarSize - Spacing.s)
                .overlay {
                    Circle()
                        .strokeBorder(safe ? Color.rm.signal : Color.rm.ember, lineWidth: Stroke.focus)
                }
            // The pin's circles are a fixed size, so its initials stop growing with them.
            Text(senderInitials)
                .textStyle(.telemetry)
                .foregroundStyle(safe ? Color.rm.void : Color.rm.textPrimary)
                .dynamicTypeSize(...DynamicTypeSize.large)
        }
        .accessibilityHidden(true)
    }

    // MARK: - Bottom Bar

    private var directionsButton: some View {
        SecondaryButton(
            "Directions",
            systemImage: "map.fill",
            isDisabled: validatedCoordinate == nil
        ) {
            Haptics.shared.selection()
            validatedCoordinate?.openDirectionsInMaps(destinationName: senderDisplayName)
        }
    }

    private var bottomBar: some View {
        // Side by side, so the map and the Medical ID keep the height; stacked at accessibility sizes.
        let buttons = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: Spacing.m))
            : AnyLayout(HStackLayout(spacing: Spacing.m))
        return VStack(spacing: Spacing.m) {
          buttons {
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

            // At accessibility sizes Directions sits under the address instead, so only the call is pinned
            // and the address and Medical ID keep the room.
            if !dynamicTypeSize.isAccessibilitySize { directionsButton }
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
        .padding(.top, Spacing.m)
        .padding(.bottom, Spacing.l)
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
        let viewer = await viewerCountry()
        if let cached = PlaceNameCache.shared.cachedPlace(for: coordinate) {
            placeLine = Self.addressLine(cached.fullLine, city: cached.shortName, viewerCountry: viewer)
            return
        }
        if let resolved = await PlaceNameCache.shared.resolve(for: coordinate) {
            placeLine = Self.addressLine(resolved.fullLine, city: resolved.shortName, viewerCountry: viewer)
        }
    }

    /// The country the viewer is actually in, from their own location's place name (the same cache), so a
    /// domestic address drops its country even when the phone's locale is set to another region.
    private func viewerCountry() async -> String? {
        guard let own = model.location, own.isValidLocation else { return nil }
        var place = PlaceNameCache.shared.cachedPlace(for: own)
        if place == nil { place = await PlaceNameCache.shared.resolve(for: own) }
        return place.flatMap { Self.country(in: $0.fullLine) }
    }

    /// The trailing country of a geocoder line, when it is one.
    static func country(in line: String) -> String? {
        let parts = line.components(separatedBy: ", ")
        guard parts.count > 1, let last = parts.last,
              Locale.Region.isoRegions.contains(where: { Locale.current.localizedString(forRegionCode: $0.identifier) == last })
        else { return nil }
        return last
    }

    /// "Coit Tower, 1 Telegraph Hill Blvd, San Francisco": the geocoder's line ends at the city (no state or
    /// postal code), and keeps the country only when it is known not to be the viewer's own: with no region
    /// on this iPhone's locale it is left out rather than shown for a likely-domestic address.
    static func addressLine(_ line: String, city: String, viewerRegion: Locale.Region? = Locale.current.region,
                            viewerCountry: String? = nil) -> String {
        func name(_ region: Locale.Region) -> String? {
            Locale.current.localizedString(forRegionCode: region.identifier)
        }
        var parts = line.components(separatedBy: ", ")
        let country = country(in: line)
        if country != nil { parts.removeLast() }
        if let index = parts.lastIndex(where: { $0.localizedStandardContains(city) }) {
            parts = Array(parts[...index])
            parts[index] = city
        }
        // Where the viewer is wins over the locale's region; with neither, leave the country out.
        let viewers = viewerCountry ?? viewerRegion.flatMap(name)
        if let country, let viewers, country != viewers {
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
            ownerUID: PreviewPersona.mayaAccountID,
            senderName: "Maya Rivera",
            kind: .manualSOS,
            location: nil,
            alertedAt: .now.addingTimeInterval(-120)
        )
    )
    .previewApp(.incoming)
}

#Preview("Incoming Alert · AX3") {
    IncomingAlertView(alert: PreviewPersona.incomingAlert())
        .previewApp(.incoming)
        .environment(\.dynamicTypeSize, .accessibility3)
}
