import Foundation

public struct HeartRateSample: Codable, Sendable, Equatable {
    public var bpm: Int
    public var at: Date

    public init(bpm: Int, at: Date) {
        self.bpm = bpm
        self.at = at
    }
}

public enum HeartRateFinding: Sendable, Equatable {
    case steady(bpm: Int)
    /// The sensor gave no usable reading. Never an anomaly.
    case noSignal
    /// Sustained at or above `HeartRateAnalyzer.high`. Raise an alert.
    case tooHigh(bpm: Int)
    /// Sustained at or below `HeartRateAnalyzer.low`. Raise an alert.
    case tooLow(bpm: Int)

    public var isAlert: Bool {
        switch self {
        case .tooHigh, .tooLow: true
        case .steady, .noSignal: false
        }
    }
}

/// Fixed rules over a sliding window of heart-rate samples. It replaces Android's language-model analysis
/// (`HealthMonitoringService.analyzeHealthStatus`): a model must not decide whether to raise a medical alert.
///
/// An alert needs a sustained run: consecutive readings, no gap between them, all on the same side of a
/// threshold, spanning `sustained` seconds and at least `minimumReadings` readings. One spike never alerts
/// (Android V4), a dropout never alerts, and low readings alert whatever the activity (Android V5).
///
/// Dropped from Android: the "more than 50 % above baseline" rule (`HealthMonitoringService.kt:376-429`,
/// rule 3). Without reliable activity context a brisk walk or a flight of stairs crosses it.
// ponytail: no exercise input yet, so a hard run above 180 bpm starts a countdown; feed motion activity when wired.
public struct HeartRateAnalyzer: Sendable {
    /// `HEART_RATE_CRITICAL_HIGH` = 180 (`EmergencyConstants.kt:23`, `HealthConstants.kt:19`).
    public static let high = 180
    /// `HEART_RATE_LOW_THRESHOLD` = 40 (`EmergencyConstants.kt:22`, `HealthConstants.kt:15`).
    public static let low = 40
    /// Readings outside this range are sensor errors, not heartbeats. New: a chest strap reports 0 without
    /// skin contact, and nothing outside 20...250 is a reading a person can have
    /// (Android `validateHeartRate` caps entry at 250, `ValidationUtils.kt:262`).
    public static let plausible = 20...250
    /// `CONTINUOUS_ANOMALY_THRESHOLD` = 3 consecutive anomalies (`HealthConstants.kt:49`).
    public static let minimumReadings = 3
    /// 3 readings x `HEART_RATE_SAMPLE_INTERVAL_MS` 5 s (`EmergencyConstants.kt:20`) = 15 s, so a 1 Hz strap
    /// needs the same 15 s of evidence as Android's 5 s polling.
    public static let sustained: TimeInterval = 15
    /// Two missed 5 s samples break a run (2 x `HEART_RATE_SAMPLE_INTERVAL_MS`).
    public static let maximumGap: TimeInterval = 10
    /// `ANOMALY_DETECTION_WINDOW_MS` = 60 s (`HealthConstants.kt:48`).
    public static let window: TimeInterval = 60
    /// After an alert, no new alert for `HEALTH_ALERT_WINDOW_MINUTES` = 5 min (`EmergencyConstants.kt:24`), so
    /// "I'm OK" is not followed by another countdown 15 s later.
    public static let cooldown: TimeInterval = 5 * 60

    public private(set) var samples: [HeartRateSample] = []
    private var lastAlert: Date?

    public init() {}

    public mutating func ingest(_ sample: HeartRateSample) -> HeartRateFinding {
        guard Self.plausible.contains(sample.bpm) else { return .noSignal }
        samples.removeAll { $0.at <= sample.at.addingTimeInterval(-Self.window) }
        samples.append(sample)

        let finding = evaluate()
        if finding.isAlert {
            if let lastAlert, sample.at.timeIntervalSince(lastAlert) < Self.cooldown { return .steady(bpm: sample.bpm) }
            lastAlert = sample.at
        }
        return finding
    }

    private func evaluate() -> HeartRateFinding {
        guard let latest = samples.last else { return .noSignal }
        let isHigh = latest.bpm >= Self.high
        let isLow = latest.bpm <= Self.low
        guard isHigh || isLow else { return .steady(bpm: latest.bpm) }

        var start = latest
        var count = 0
        var later = latest
        for sample in samples.reversed() {
            guard later.at.timeIntervalSince(sample.at) <= Self.maximumGap,
                  isHigh ? sample.bpm >= Self.high : sample.bpm <= Self.low else { break }
            start = sample
            later = sample
            count += 1
        }
        guard count >= Self.minimumReadings, latest.at.timeIntervalSince(start.at) >= Self.sustained else {
            return .steady(bpm: latest.bpm)
        }
        return isHigh ? .tooHigh(bpm: latest.bpm) : .tooLow(bpm: latest.bpm)
    }
}
