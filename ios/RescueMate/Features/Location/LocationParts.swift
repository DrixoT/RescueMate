import CoreLocation
import MapKit
import RescueMateCore
import SwiftUI

extension Coordinate {
    var clCoordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }

    /// A fix worth showing: on the globe, with a real accuracy, and not the (0, 0) a broken source reports.
    var isUsable: Bool {
        CLLocationCoordinate2DIsValid(clCoordinate) && accuracy >= 0 && !(latitude == 0 && longitude == 0)
    }

    /// "37.7955° N, 122.3937° W", for when there's no place name.
    var readable: String {
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(4))
        return "\(abs(latitude).formatted(format))° \(latitude >= 0 ? "N" : "S"), "
            + "\(abs(longitude).formatted(format))° \(longitude >= 0 ? "E" : "W")"
    }

    /// The same place to within about 100 m, so the name is looked up once per neighbourhood, not per fix.
    var geocodeKey: String {
        "\((latitude * 1_000).rounded()),\((longitude * 1_000).rounded())"
    }

    var mapsURL: URL? { URL(string: "https://maps.apple.com/?ll=\(latitude),\(longitude)") }

    func region(minimumSpan metres: Double) -> MKCoordinateRegion {
        let span = max(accuracy * 8, metres)
        return MKCoordinateRegion(center: clCoordinate, latitudinalMeters: span, longitudinalMeters: span)
    }
}

/// The street-level name of a place, or `nil` when it can't be found.
func placeName(for coordinate: Coordinate) async -> String? {
    let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
    guard let request = MKReverseGeocodingRequest(location: location),
          let item = try? await request.mapItems.first else { return nil }
    return item.address?.shortAddress ?? item.name
}

/// Where you are on the map: a pink point with a white ring, grey once the fix is old.
struct LocationDot: View {
    let isCurrent: Bool

    var body: some View {
        Circle()
            .fill(isCurrent ? Color.rm.pink : Color.rm.textTertiary)
            .frame(width: Metrics.iconSmall, height: Metrics.iconSmall)
            .overlay(Circle().strokeBorder(Color.rm.textPrimary, lineWidth: Stroke.ring))
            .accessibilityHidden(true)
    }
}
