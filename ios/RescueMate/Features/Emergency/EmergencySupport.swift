import CoreLocation
import MapKit
import MessageUI
import RescueMateCore
import SwiftUI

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

    /// Formats a list of names into natural English ("Maya", "Maya and Sam", "Maya, Sam and Jordan").
    static func joinNames(_ names: [String]) -> String {
        switch names.count {
        case 0: return "your circle"
        case 1: return names[0]
        case 2: return "\(names[0]) and \(names[1])"
        default:
            let head = names.dropLast().joined(separator: ", ")
            return "\(head) and \(names[names.count - 1])"
        }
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
