import CoreLocation
import MapKit
import MessageUI
import RescueMateCore
import SwiftUI
import UIKit

// MARK: - Coordinate Validation & Formatting

extension Coordinate {
    /// True when latitude and longitude are finite, in range, and not the (0, 0) sentinel.
    var isValidLocation: Bool {
        latitude.isFinite
            && longitude.isFinite
            && (-90.0...90.0).contains(latitude)
            && (-180.0...180.0).contains(longitude)
            && !(abs(latitude) < 1e-6 && abs(longitude) < 1e-6)
    }

    var clLocation: CLLocation {
        CLLocation(latitude: latitude, longitude: longitude)
    }

    /// Hemisphere-aware coordinates (e.g. "37.80° N, 122.39° W").
    var formattedCoordinates: String {
        let latDir = latitude >= 0 ? "N" : "S"
        let lonDir = longitude >= 0 ? "E" : "W"
        return String(format: "%.2f° %@, %.2f° %@", abs(latitude), latDir, abs(longitude), lonDir)
    }

    /// Plain-language accuracy string (e.g. "Accurate to 6 m").
    var formattedAccuracy: String {
        let metres = max(1, Int(accuracy.rounded()))
        return "Accurate to \(metres) m"
    }

    /// Apple Maps link built strictly from validated numeric coordinates, never from free-text strings.
    var appleMapsShareString: String? {
        guard isValidLocation else { return nil }
        return String(format: "https://maps.apple.com/?ll=%.6f,%.6f", latitude, longitude)
    }

    /// Opens driving directions in Apple Maps using validated numeric coordinates only.
    func openDirectionsInMaps(destinationName: String) {
        guard isValidLocation else { return }
        let item = MKMapItem(location: clLocation, address: nil)
        item.name = destinationName
        item.openInMaps(launchOptions: [
            MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDriving
        ])
    }
}

// MARK: - Polite Cached Reverse Geocoder

/// Resolves validated coordinates to a city or street label via iOS 26 `MKReverseGeocodingRequest`,
/// caching on a ~100 m grid so repeated ticks never throttle MapKit's geocoder.
@MainActor
final class PlaceNameCache {
    static let shared = PlaceNameCache()

    struct Place: Equatable {
        var shortName: String
        var fullLine: String
    }

    private var cache: [String: Place] = [:]

    private init() {}

    func cachedPlace(for coordinate: Coordinate) -> Place? {
        guard coordinate.isValidLocation else { return nil }
        return cache[Self.gridKey(for: coordinate)]
    }

    func resolve(for coordinate: Coordinate) async -> Place? {
        guard coordinate.isValidLocation else { return nil }
        let key = Self.gridKey(for: coordinate)
        if let existing = cache[key] { return existing }

        guard let request = MKReverseGeocodingRequest(location: coordinate.clLocation) else {
            return nil
        }

        do {
            let items = try await request.mapItems
            guard let item = items.first else { return nil }
            let reps = item.addressRepresentations
            let city = reps?.cityName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let cityContext = reps?.cityWithContext?.trimmingCharacters(in: .whitespacesAndNewlines)
            let full = reps?.fullAddress(includingRegion: false, singleLine: true)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let short = (city?.isEmpty == false ? city : nil)
                ?? (cityContext?.isEmpty == false ? cityContext : nil)
                ?? item.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            let detailed = (full?.isEmpty == false ? full : nil) ?? short

            guard let short, !short.isEmpty else { return nil }
            let place = Place(shortName: short, fullLine: detailed ?? short)
            cache[key] = place
            return place
        } catch {
            return nil
        }
    }

    private static func gridKey(for coordinate: Coordinate) -> String {
        let lat = (coordinate.latitude * 1000).rounded() / 1000
        let lon = (coordinate.longitude * 1000).rounded() / 1000
        return "\(lat),\(lon)"
    }
}

// MARK: - Trigger Copy & Contact Helpers

extension TriggerKind {
    /// Plain first-person description shown to the person whose emergency is active.
    var selfReason: String {
        switch self {
        case .manualSOS: "You held SOS"
        case .fallDetected: "Possible fall detected"
        case .abnormalHeartRate: "Unusual heart rate"
        case .incoming: "Emergency alert"
        }
    }

    /// Plain third-person description shown to a contact receiving an incoming alert.
    var incomingReason: String {
        switch self {
        case .manualSOS: "Held SOS"
        case .fallDetected: "Possible fall detected"
        case .abnormalHeartRate: "Unusual heart rate"
        case .incoming: "Emergency alert"
        }
    }

    var systemImage: String {
        switch self {
        case .manualSOS: "hand.raised.fill"
        case .fallDetected: "figure.fall"
        case .abnormalHeartRate: "heart.fill"
        case .incoming: "bell.and.waves.left.and.right.fill"
        }
    }
}

enum EmergencyHelpers {
    /// Top padding that starts content `Spacing.l` below the alerting cap's rim. The rim is measured in
    /// the Eclipse's space (the full screen, ignoring safe areas), so this holds on every iPhone size.
    /// `proxy` must read the screen's safe area (a reader that fills the screen and respects it).
    /// Measured from the reader's own size and insets, never its global frame: the emergency layer arrives
    /// scaled, and a global frame read mid-arrival would place the content off its resting spot until the
    /// next layout pass corrected it.
    static func alertingContentTop(in proxy: GeometryProxy) -> CGFloat {
        let insets = proxy.safeAreaInsets
        let screenHeight = insets.top + proxy.size.height + insets.bottom
        let rimBottom = screenHeight * EclipseGeometry.alertingRimBottomY
        return max(Spacing.l, rimBottom + Spacing.l - insets.top)
    }

    static func firstName(of fullName: String) -> String {
        let trimmed = fullName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.split(whereSeparator: \.isWhitespace).first else {
            return trimmed
        }
        return String(first)
    }

    /// Builds a `tel:` URL from a validated emergency or E.164 phone number.
    static func phoneURL(for number: String) -> URL? {
        let trimmed = number.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let hasPlus = trimmed.hasPrefix("+")
        let digits = trimmed.filter(\.isNumber)
        guard !digits.isEmpty else { return nil }
        let dialString = (hasPlus ? "+" : "") + digits
        return URL(string: "tel://\(dialString)")
    }

    /// Builds the short fallback SMS body pre-filled in the system message composer.
    static func fallbackMessageBody(
        senderName: String,
        kind: TriggerKind,
        location: Coordinate?,
        medicalSummary: String?
    ) -> String {
        let who = senderName.trimmingCharacters(in: .whitespacesAndNewlines)
        let opener = who.isEmpty ? "I need help." : "\(who) needs help."
        var parts = [opener]
        switch kind {
        case .manualSOS: parts.append("Triggered SOS in RescueMate.")
        case .fallDetected: parts.append("Possible fall detected by RescueMate.")
        case .abnormalHeartRate: parts.append("Unusual heart rate detected by RescueMate.")
        case .incoming: parts.append("Emergency alert from RescueMate.")
        }
        if let link = location?.appleMapsShareString {
            parts.append("Location: \(link)")
        }
        if let summary = medicalSummary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
            parts.append(summary)
        }
        return parts.joined(separator: " ")
    }

    /// Builds a short all-clear SMS body when the user wants to reassure their circle manually.
    static func safeMessageBody(senderName: String) -> String {
        let who = senderName.trimmingCharacters(in: .whitespacesAndNewlines)
        return who.isEmpty ? "I'm safe. The RescueMate alert has ended." : "\(who) is safe. The RescueMate alert has ended."
    }
}

// MARK: - Call Emergency Services

/// The compact "Call <local emergency number>" glass control for a screen's top bar, so emergency
/// services are one tap away without waiting for anything else (Assist, the countdown).
struct EmergencyCallButton: View {
    @Environment(\.openURL) private var openURL

    let number: String
    var onCall: () -> Void = {}

    var body: some View {
        Button {
            Haptics.shared.selection()
            onCall()
            if let url = EmergencyHelpers.phoneURL(for: number) { openURL(url) }
        } label: {
            Label("Call \(number)", systemImage: "phone.fill")
                .textStyle(.headline)
                .foregroundStyle(Color.rm.textPrimary)
                .fixedSize()
                .padding(.horizontal, Spacing.l)
                .frame(minHeight: Metrics.minHitTarget)
                .liquidGlassChrome(cornerRadius: Radius.chip, interactive: true)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Calls emergency services")
    }
}

// MARK: - Resolved Emergency

/// What a resolved emergency screen may say, chosen from the outcome and where its cancel or all-clear
/// stands (`ResolutionDelivery`). Nothing here claims more than the server has confirmed.
struct ResolvedCopy: Equatable {
    enum Mark: Equatable {
        /// A settled state: a still status pill.
        case status(String, tone: StatusTone, systemImage: String)
        /// Still being sent: the same pill with a breathing dot and one word for what is in flight.
        case working(String)
    }

    var mark: Mark
    var title: String
    var detail: String?
    /// The outbox keeps sending after the screen closes; say so while it is.
    var keepsTrying = false

    static let keepsTryingNote = "RescueMate keeps trying after you close this screen."

    /// A cancelled countdown: "nobody was alerted" only once the server has stopped it, or when nothing was
    /// ever sent to it.
    static func cancelled(_ delivery: ResolutionDelivery, isProtectionOn: Bool) -> ResolvedCopy {
        switch delivery {
        case .delivered, .notNeeded:
            ResolvedCopy(
                mark: .status("Cancelled", tone: .signal, systemImage: "checkmark.circle.fill"),
                title: "Cancelled. Nobody was alerted.",
                detail: isProtectionOn
                    ? "Protection is still on. Return to Guard whenever you're ready."
                    : "Return to Guard whenever you're ready."
            )
        case .sending:
            ResolvedCopy(
                mark: .working("Cancelling"),
                title: "Cancelling…",
                detail: "Making sure nobody in your circle gets an alert.",
                keepsTrying: true
            )
        case .retrying:
            ResolvedCopy(
                mark: .status("Not confirmed", tone: .amber, systemImage: "exclamationmark.triangle.fill"),
                title: "We couldn't confirm the cancel yet. Still trying.",
                detail: "If your circle is alerted, tell them you're OK.",
                keepsTrying: true
            )
        case .refused(let refusal):
            switch refusal.code {
            case Refusal.alreadyEnded:
                ResolvedCopy(
                    mark: .status("Ended", tone: .neutral, systemImage: "checkmark.circle"),
                    title: "This alert had already ended",
                    detail: "Our servers have nothing more to send for it."
                )
            case Refusal.notFound:
                ResolvedCopy(
                    mark: .status("Cancelled", tone: .neutral, systemImage: "checkmark.circle"),
                    title: "Cancelled on this iPhone",
                    detail: "Our servers never received this alert, so they won't alert anyone."
                )
            default:
                ResolvedCopy(
                    mark: .status("Not cancelled", tone: .amber, systemImage: "exclamationmark.triangle.fill"),
                    title: "We couldn't cancel on our servers",
                    detail: "\(refusal.message) If your circle is alerted, tell them you're OK."
                )
            }
        }
    }

    /// Server acceptance marks the person safe. Receipts say what happened to the texts.
    static func markedSafe(_ delivery: ResolutionDelivery, receipts: [AllClearReceipt] = [],
                           awaitsRecipients: Bool = false) -> ResolvedCopy {
        switch delivery {
        case .delivered:
            ResolvedCopy(
                mark: .status("Marked safe", tone: .signal, systemImage: "checkmark.circle.fill"),
                title: "You're marked safe",
                detail: allClearDetail(receipts, awaitsRecipients: awaitsRecipients)
            )
        case .notNeeded:
            ResolvedCopy(
                mark: .status("Ended", tone: .signal, systemImage: "checkmark.circle.fill"),
                title: "Alert ended",
                detail: "Nobody had been alerted, so there's nobody to tell."
            )
        case .sending:
            ResolvedCopy(mark: .working("Sending"), title: "Telling your circle you're safe…", keepsTrying: true)
        case .retrying:
            ResolvedCopy(
                mark: .status("Not sent yet", tone: .amber, systemImage: "exclamationmark.triangle.fill"),
                title: "Still telling your circle you're safe",
                detail: "Your phone hasn't got through yet. Text them so they don't worry.",
                keepsTrying: true
            )
        case .refused(let refusal):
            switch refusal.code {
            case Refusal.alreadyEnded:
                ResolvedCopy(
                    mark: .status("Ended", tone: .neutral, systemImage: "checkmark.circle"),
                    title: "Alert ended",
                    detail: "This alert had already ended, so there was nothing more to tell your circle."
                )
            case Refusal.notFound:
                ResolvedCopy(
                    mark: .status("Not sent", tone: .amber, systemImage: "exclamationmark.triangle.fill"),
                    title: "The all-clear wasn't sent",
                    detail: "Our servers never received this alert. If you reached anyone yourself, text them that you're safe."
                )
            default:
                ResolvedCopy(
                    mark: .status("Not sent", tone: .amber, systemImage: "exclamationmark.triangle.fill"),
                    title: "The all-clear wasn't sent",
                    detail: refusal.message
                )
            }
        }
    }

    private static func allClearDetail(_ receipts: [AllClearReceipt], awaitsRecipients: Bool) -> String {
        let failed = receipts.filter {
            if case .failed = $0.state { true } else { false }
        }
        if !failed.isEmpty {
            return "\(allClearNames(failed)) didn't get the text. Call or text them so they don't worry."
        }
        guard !awaitsRecipients, !receipts.isEmpty, receipts.allSatisfy({ $0.state == .sent }) else {
            return "Everyone who was alerted is being texted that you're OK."
        }
        if receipts.count > 3 { return "Everyone alerted has been texted that you're OK." }
        let verb = receipts.count == 1 ? "has" : "have"
        return "\(allClearNames(receipts)) \(verb) been texted that you're OK."
    }

    private static func allClearNames(_ receipts: [AllClearReceipt]) -> String {
        let fullNames = receipts.map { $0.contact?.name ?? "A contact" }
        let firstNames = receipts.map { $0.contact.map { EmergencyHelpers.firstName(of: $0.name) } ?? "A contact" }
        let names = Set(firstNames).count == firstNames.count ? firstNames : fullNames
        guard names.count > 1, let last = names.last else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + last
    }

    var announcement: String {
        [title, detail, keepsTrying ? Self.keepsTryingNote : nil].compactMap(\.self).joined(separator: " ")
    }
}

/// The resolved screen shared by the countdown (cancelled) and alerting (marked safe): one status, one
/// headline, detail, optional receipts and actions, and the way back to Guard in every case.
/// VoiceOver hears the copy on arrival and again whenever it changes.
struct ResolvedEmergencyView<Actions: View, FailedActions: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let copy: ResolvedCopy
    let receipts: [AllClearReceipt]
    let onDone: () -> Void
    let failedActions: (EmergencyContact) -> FailedActions
    let actions: Actions

    init(copy: ResolvedCopy, receipts: [AllClearReceipt] = [], onDone: @escaping () -> Void,
         @ViewBuilder failedActions: @escaping (EmergencyContact) -> FailedActions = { _ in EmptyView() },
         @ViewBuilder actions: () -> Actions) {
        self.copy = copy
        self.receipts = receipts
        self.onDone = onDone
        self.failedActions = failedActions
        self.actions = actions()
    }

    @ViewBuilder private var mark: some View {
        switch copy.mark {
        case .status(let label, let tone, let systemImage):
            StatusPill(label, tone: tone, systemImage: systemImage, isLive: false)
        case .working(let label):
            StatusPill(label, tone: .neutral, isLive: true)
        }
    }

    var body: some View {
        // Laid out from the Eclipse's own geometry: the mark sits inside the dark disc and the words begin
        // below its lower rim, so no text ever crosses the bright ring.
        GeometryReader { safe in
            let insets = safe.safeAreaInsets
            let full = CGSize(width: safe.size.width, height: safe.size.height + insets.top + insets.bottom)
            let orbCenter = EclipseGeometry.guardOrbCenter(in: full)
            let orbCenterY = orbCenter.y - insets.top
            let orbBottom = orbCenterY + EclipseGeometry.guardOrbDiameter(in: full) / 2

            ZStack(alignment: .top) {
                mark
                    .position(x: orbCenter.x, y: orbCenterY)

                ScrollView {
                    VStack(spacing: Spacing.l) {
                        Text(copy.title)
                            .textStyle(.screenTitle)
                            .foregroundStyle(Color.rm.textPrimary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)

                        if let detail = copy.detail {
                            Text(detail)
                                .textStyle(.body)
                                .foregroundStyle(Color.rm.textSecondary)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        if !receipts.isEmpty {
                            receiptRows.transition(.opacity)
                        }

                        actions

                        if copy.keepsTrying {
                            Text(ResolvedCopy.keepsTryingNote)
                                .textStyle(.footnote)
                                .foregroundStyle(Color.rm.textTertiary)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, Spacing.gutter)
                    .padding(.top, Spacing.hero)
                    .padding(.bottom, Spacing.m)
                    .animation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion), value: receipts)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(receipts.isEmpty ? .hidden : .visible)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    PrimaryButton("Return to Guard") {
                        Haptics.shared.selection()
                        onDone()
                    }
                    .padding(.horizontal, Spacing.gutter)
                    .padding(.top, Spacing.xl)
                    .padding(.bottom, Spacing.l)
                    .background(alignment: .bottom) {
                        BottomFade()
                            .ignoresSafeArea(edges: .bottom)
                    }
                }
                .padding(.top, orbBottom)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { UIAccessibility.post(notification: .announcement, argument: copy.announcement) }
        .onChange(of: copy) { _, updated in
            UIAccessibility.post(notification: .announcement, argument: updated.announcement)
        }
    }

    private var receiptTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .offset(y: Motion.staggerRise))
    }

    private var receiptRows: some View {
        GlassCard(padding: Spacing.l) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(receipts.enumerated()), id: \.element.contactID) { index, receipt in
                    VStack(alignment: .leading, spacing: Spacing.s) {
                        if index > 0 {
                            Divider().overlay(Color.rm.line)
                        }
                        receiptRow(receipt)
                        if case .failed = receipt.state, let contact = receipt.contact {
                            failedActions(contact)
                                .padding(.bottom, Spacing.m)
                                .transition(receiptTransition)
                        }
                    }
                    .staggerReveal(index: index)
                    .transition(.opacity)
                }
            }
        }
    }

    private func receiptRow(_ receipt: AllClearReceipt) -> some View {
        let name = receipt.contact?.name ?? "A contact"
        let status: ContactAlertStatus?
        let word: String
        switch receipt.state {
        case .sending: (status, word) = (nil, "Sending")
        case .sent: (status, word) = (.texted, "Texted")
        case .failed: (status, word) = (.failed, "Failed")
        }
        let firstName = receipt.contact.map { EmergencyHelpers.firstName(of: $0.name) } ?? name
        let detail = status == nil ? word : receipt.contact?.relationship ?? ""
        return ContactRow(name: name, relationship: detail, status: status, isEmbedded: true)
            .accessibilityLabel("\(firstName), \(word.lowercased())")
    }
}

// MARK: - System Message Composer

struct MessageDraft: Identifiable, Equatable {
    let id = UUID()
    let recipients: [String]
    let body: String
}

/// Presents Apple's native Messages composer pre-filled with recipients and body; the person sends it.
struct MessageComposerSheet: UIViewControllerRepresentable {
    let recipients: [String]
    let body: String
    let onFinish: () -> Void

    static var canSendText: Bool {
        MFMessageComposeViewController.canSendText()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onFinish: onFinish)
    }

    func makeUIViewController(context: Context) -> MFMessageComposeViewController {
        let controller = MFMessageComposeViewController()
        controller.recipients = recipients
        controller.body = body
        controller.messageComposeDelegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: MFMessageComposeViewController, context: Context) {}

    final class Coordinator: NSObject, @preconcurrency MFMessageComposeViewControllerDelegate {
        let onFinish: () -> Void

        init(onFinish: @escaping () -> Void) {
            self.onFinish = onFinish
        }

        @MainActor
        func messageComposeViewController(
            _ controller: MFMessageComposeViewController,
            didFinishWith result: MessageComposeResult
        ) {
            controller.dismiss(animated: true)
            onFinish()
        }
    }
}

extension View {
    /// Content that scrolls up fades out just below the alerting rim instead of crossing it. Nothing is
    /// drawn over the rim itself, so it stays white-hot (a scrim there dims it to grey).
    func fadesBelowAlertingRim(contentTop: CGFloat) -> some View {
        mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: Spacing.l)
                    .padding(.top, max(0, contentTop - Spacing.l))
                Color.black
            }
            .ignoresSafeArea(edges: .bottom)
        }
        // Only the status bar gets a scrim: the clock and battery sit where the rim leaves the screen.
        .background(alignment: .top) {
            EclipseScrim(placement: .top)
                .frame(height: Spacing.m)
                .ignoresSafeArea(edges: .top)
        }
    }
}
