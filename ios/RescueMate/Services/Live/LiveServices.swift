import Foundation

/// Construct once at app launch. The app delegate forwards APNs callbacks to this notifications instance.
struct LiveServices {
    let location = LiveLocationService()
    let motion = LiveMotionService()
    let heartRate = LiveHeartRateService()
    let notifications = LiveNotificationService()
    let contactsImporter = LiveContactsImporter()
    let permissions: LivePermissionsService

    init() {
        permissions = LivePermissionsService(location: location, motion: motion, notifications: notifications, heartRate: heartRate)
        #if DEBUG
        LiveLocationService.checkFixValidity()
        LiveMotionService.checkConversion()
        LiveHeartRateService.checkMeasurementParser()
        #endif
    }
}

/// Main-actor fan-out with bounded buffers and a hook to release hardware on cancellation.
final class LiveStreams<Value: Sendable> {
    private var listeners: [UUID: AsyncStream<Value>.Continuation] = [:]
    var hasListeners: Bool { !listeners.isEmpty }

    func stream(initial: Value? = nil, buffer: Int = 1, onTermination: (@MainActor () -> Void)? = nil)
        -> AsyncStream<Value> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<Value>.makeStream(bufferingPolicy: .bufferingNewest(buffer))
        listeners[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in
                self?.listeners.removeValue(forKey: id)
                onTermination?()
            }
        }
        if let initial { continuation.yield(initial) }
        return stream
    }

    func send(_ value: Value) {
        for listener in listeners.values { listener.yield(value) }
    }
}

enum LiveServiceError: LocalizedError {
    case locationAccess, locationUnavailable, locationTimedOut, locationBackgroundUnavailable, locationNeedsForeground
    case motionUnavailable, motionDenied
    case bluetoothOff, bluetoothDenied, bluetoothUnavailable, bluetoothBusy
    case sensorMissing, sensorTimedOut, sensorDisconnected, sensorIncompatible
    case notificationsDenied, notificationAuthorization, notificationScheduling, pushRegistration
    case pickerBusy, pickerUnavailable, invalidContact(String)

    var errorDescription: String? {
        switch self {
        case .locationAccess: "Allow RescueMate to use your location in Settings."
        case .locationUnavailable: "This iPhone couldn’t get a location right now."
        case .locationTimedOut: "This iPhone couldn’t get a recent location in time."
        case .locationBackgroundUnavailable: "Background location isn’t available in this build."
        case .locationNeedsForeground: "Open RescueMate to start sharing your location."
        case .motionDenied: "Allow RescueMate to use Motion & Fitness in Settings."
        case .motionUnavailable: "This iPhone couldn’t read the accelerometer."
        case .bluetoothOff: "Turn Bluetooth on to connect a heart-rate sensor."
        case .bluetoothDenied: "Allow RescueMate to use Bluetooth in Settings."
        case .bluetoothUnavailable: "Bluetooth heart-rate sensors aren’t available right now."
        case .bluetoothBusy: "Wait for the current sensor connection to finish."
        case .sensorMissing: "The heart-rate sensor is out of reach. Bring it close and scan again."
        case .sensorTimedOut: "The heart-rate sensor didn’t connect in time."
        case .sensorDisconnected: "The heart-rate sensor disconnected. Move it closer and try again."
        case .sensorIncompatible: "This sensor didn’t provide Bluetooth heart-rate measurements."
        case .notificationsDenied: "Allow RescueMate notifications in Settings."
        case .notificationAuthorization: "This iPhone couldn’t request notification permission."
        case .notificationScheduling: "This iPhone couldn’t schedule the emergency notification."
        case .pushRegistration: "This iPhone couldn’t register for remote notifications."
        case .pickerBusy: "Finish choosing the current contact first."
        case .pickerUnavailable: "The contact picker couldn’t open. Try again or add the person by hand."
        case .invalidContact(let message): message
        }
    }
}
