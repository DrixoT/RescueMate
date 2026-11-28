import SwiftUI

// MARK: - Eclipse Legibility Scrim (DESIGN.md §9)

/// Placement options for pure-black legibility scrims over the bright Eclipse corona.
enum EclipseScrimPlacement: Sendable {
    /// Fades from pure black at the top edge down to transparent (under headers and navigation).
    case top
    /// Fades from pure black at the bottom edge up to transparent (under bottom controls).
    case bottom
    /// Soft radial black pool behind centered hero numerals or captions over the corona rim.
    case radial
    /// Full-surface veil for dense copy laid directly over high-energy states.
    case full
}

/// Pure-`void` legibility veil ensuring body text (>= 4.5:1) and large glyphs (>= 3:1)
/// stay readable whenever content crosses the bright Eclipse rim.
struct EclipseScrim: View {
    let placement: EclipseScrimPlacement

    var body: some View {
        switch placement {
        case .top:
            LinearGradient(
                stops: [
                    .init(color: Color.rm.scrimStrong, location: 0.0),
                    .init(color: Color.rm.scrimMedium, location: 0.55),
                    .init(color: .clear, location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)

        case .bottom:
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: Color.rm.scrimMedium, location: 0.45),
                    .init(color: Color.rm.scrimStrong, location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)

        case .radial:
            GeometryReader { proxy in
                let radius = max(proxy.size.width, proxy.size.height) * Metrics.scrimRadialRadiusMultiplier
                RadialGradient(
                    stops: [
                        .init(color: Color.rm.scrimStrong, location: 0.0),
                        .init(color: Color.rm.scrimMedium, location: 0.52),
                        .init(color: .clear, location: 1.0),
                    ],
                    center: .center,
                    startRadius: 0,
                    endRadius: max(radius, 1)
                )
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)

        case .full:
            Color.rm.scrimMedium
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

extension View {
    /// Places a pure-black legibility scrim behind content that may intersect the bright Eclipse rim.
    func eclipseScrim(_ placement: EclipseScrimPlacement = .radial) -> some View {
        background {
            EclipseScrim(placement: placement)
        }
    }
}
