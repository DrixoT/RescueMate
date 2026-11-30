import Foundation

/// One accelerometer reading in m/s², gravity included (CoreMotion reports g: multiply by 9.80665).
/// `time` is the sensor's monotonic timestamp in seconds, not wall-clock time.
public struct AccelerationSample: Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var z: Double
    public var time: TimeInterval

    public init(x: Double, y: Double, z: Double, time: TimeInterval) {
        self.x = x
        self.y = y
        self.z = z
        self.time = time
    }

    public var magnitude: Double { (x * x + y * y + z * z).squareRoot() }
}

/// Android's fall algorithm (`EmergencyDetectionService.kt:287-373`): a hard impact followed by stillness.
///
/// Kept: impact above 25 m/s², stillness within 2 m/s², 3 s.
/// Changed, because the Android version could never fire on a real phone (Android fall V2):
/// - Stillness is measured as distance from gravity, `| |a| - g | < 2`. Android compared the raw magnitude
///   with 2 m/s², but a phone at rest reads about 9.81.
/// - Stillness must be continuous for 3 s. Android accepted one low sample 3 s after the impact.
/// What remains of Android's 3 s window: movement is allowed for 3 s after the impact (the bounce); movement
/// after that ends the candidate. A new impact restarts it.
///
/// It will also fire when a dropped phone lies untouched for 3 s. The countdown that follows is the guard.
public struct FallDetector: Sendable {
    /// `FALL_THRESHOLD` = 25 m/s² (`EmergencyDetectionService.kt:302`).
    public static let impact = 25.0
    /// `STATIONARY_THRESHOLD` = 2 m/s² (`EmergencyDetectionService.kt:303`), now around gravity.
    public static let stillness = 2.0
    /// `STATIONARY_DURATION_MS` = 3 000 ms (`EmergencyDetectionService.kt:304`): the bounce allowance and the
    /// length of the stillness.
    public static let duration: TimeInterval = 3
    /// A gap longer than this between samples breaks a still run. New: continuity needs some sampling floor;
    /// CoreMotion delivers at 50 Hz or more. A gap longer than `duration`, or a clock running backwards, ends
    /// the candidate: an impact from before the app was suspended never triggers on the stillness after it.
    public static let maximumGap: TimeInterval = 0.5
    public static let gravity = 9.80665

    private var impactAt: TimeInterval?
    private var stillSince: TimeInterval?
    private var lastTime: TimeInterval?

    public init() {}

    /// Returns `true` once per detected fall.
    public mutating func ingest(_ sample: AccelerationSample) -> Bool {
        defer { lastTime = sample.time }
        let magnitude = sample.magnitude
        if magnitude > Self.impact {
            impactAt = sample.time
            stillSince = nil
            return false
        }
        guard let impactAt else { return false }
        // Samples stopped for longer than the whole window (the app was suspended) or the clock ran backwards:
        // nothing is known about what followed the impact, so it can no longer start a fall.
        if let lastTime, sample.time < lastTime || sample.time - lastTime > Self.duration {
            reset()
            return false
        }

        let isStill = abs(magnitude - Self.gravity) < Self.stillness
        let isContinuous = lastTime.map { sample.time - $0 <= Self.maximumGap } ?? false
        if isStill {
            if stillSince == nil || !isContinuous { stillSince = sample.time }
            if let stillSince, sample.time - stillSince >= Self.duration {
                reset()
                return true
            }
        } else {
            stillSince = nil
            if sample.time - impactAt > Self.duration { reset() }
        }
        return false
    }

    private mutating func reset() {
        impactAt = nil
        stillSince = nil
    }
}
