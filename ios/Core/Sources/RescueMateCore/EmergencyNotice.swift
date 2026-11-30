import Foundation

/// What the emergency's lock-screen notification says. The one scheduled for the deadline is neutral: when it
/// fires the phone may be suspended and cannot know what the server did, or whether anyone is in the circle.
/// It changes (`EmergencyState.notice`) only once the dispatcher confirmed it is alerting the circle, or once
/// the app offers the direct call and message.
public enum EmergencyNotice: Equatable, Sendable {
    case countdownEnded
    case circleBeingAlerted
    case callThemYourself

    public var title: String {
        switch self {
        case .countdownEnded: "Your RescueMate countdown ended"
        case .circleBeingAlerted: "Your circle is being alerted"
        case .callThemYourself: "Call your circle yourself"
        }
    }

    public var body: String {
        switch self {
        case .countdownEnded: "Open RescueMate to see where your emergency stands."
        case .circleBeingAlerted: "Open RescueMate to follow who has been called and texted."
        case .callThemYourself: "RescueMate hasn't confirmed anyone was alerted. Open it to call or text your circle."
        }
    }
}

extension EmergencyState {
    /// The update for the emergency notification now; `nil` leaves it as scheduled (`countdownEnded`).
    /// Nothing is said about a circle when it is empty.
    public var notice: EmergencyNotice? {
        guard case .alerting(_, let attempts, _, let remote) = self, remote != .noCircle else { return nil }
        if canFallBackToDirectCall { return .callThemYourself }
        return attempts.isEmpty ? nil : .circleBeingAlerted
    }
}
