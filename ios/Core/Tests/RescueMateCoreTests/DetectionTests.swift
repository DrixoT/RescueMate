import Foundation
import Testing
@testable import RescueMateCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

/// Feeds `bpm` values one per `every` seconds and returns every finding.
private func feed(_ bpms: [Int], every: TimeInterval = 5, into analyzer: inout HeartRateAnalyzer,
                  from start: TimeInterval = 0) -> [HeartRateFinding] {
    bpms.enumerated().map { i, bpm in
        analyzer.ingest(HeartRateSample(bpm: bpm, at: t0.addingTimeInterval(start + Double(i) * every)))
    }
}

private func firstAlert(_ bpms: [Int], every: TimeInterval = 5) -> Int? {
    var analyzer = HeartRateAnalyzer()
    return feed(bpms, every: every, into: &analyzer).firstIndex(where: \.isAlert)
}

@Suite struct HeartRate {
    @Test func steadyRestingRateNeverAlerts() {
        var analyzer = HeartRateAnalyzer()
        let findings = feed([72, 74, 71, 73, 70, 75, 72, 72, 76, 71], into: &analyzer)
        #expect(findings.allSatisfy { !$0.isAlert })
        #expect(findings.last == .steady(bpm: 71))
    }

    @Test func highAlertsAtTheBoundaryOnlyWhenSustained() {
        // 180 is the threshold; four 5 s readings span 15 s.
        #expect(firstAlert([180, 180, 180, 180]) == 3)
        #expect(firstAlert([179, 179, 179, 179, 179, 179]) == nil)
        #expect(firstAlert([181, 181, 181]) == nil, "3 readings over 10 s is not 15 s")
    }

    @Test func lowAlertsAtTheBoundaryWhateverTheActivity() {
        #expect(firstAlert([40, 40, 40, 40]) == 3)
        #expect(firstAlert([41, 41, 41, 41, 41]) == nil)
        #expect(firstAlert([35, 34, 33, 32]) == 3)
    }

    @Test func oneSpikeNeverAlerts() {
        #expect(firstAlert([72, 210, 72, 74, 230, 73]) == nil)
    }

    @Test func aNormalReadingBreaksTheRun() {
        #expect(firstAlert([185, 185, 185, 120, 185, 185, 185]) == nil)
    }

    @Test func fastStrapNeedsTheSameFifteenSeconds() {
        // 1 Hz: readings 0...14 span 14 s, reading 15 completes 15 s.
        #expect(firstAlert(Array(repeating: 190, count: 20), every: 1) == 15)
    }

    @Test func dropoutsAreNotAnomalies() {
        var analyzer = HeartRateAnalyzer()
        #expect(analyzer.ingest(HeartRateSample(bpm: 0, at: t0)) == .noSignal)
        #expect(analyzer.ingest(HeartRateSample(bpm: 19, at: t0)) == .noSignal)
        #expect(analyzer.ingest(HeartRateSample(bpm: 251, at: t0)) == .noSignal)
        #expect(analyzer.samples.isEmpty)
        #expect(analyzer.ingest(HeartRateSample(bpm: 20, at: t0)) == .steady(bpm: 20), "20 is plausible")
    }

    @Test func aGapLongerThanTenSecondsBreaksTheRun() {
        var analyzer = HeartRateAnalyzer()
        _ = feed([185, 185], into: &analyzer)                                // 0, 5
        let after = feed([185, 185, 185], into: &analyzer, from: 15.5)       // 15.5, 20.5, 25.5 (gap 10.5 s)
        #expect(after.allSatisfy { !$0.isAlert })
        #expect(feed([185], into: &analyzer, from: 30.5) == [.tooHigh(bpm: 185)])
    }

    @Test func aDropoutInsideTheRunIsSkippedNotCounted() {
        var analyzer = HeartRateAnalyzer()
        _ = feed([185, 185], into: &analyzer)
        #expect(analyzer.ingest(HeartRateSample(bpm: 0, at: t0.addingTimeInterval(10))) == .noSignal)
        #expect(feed([185], into: &analyzer, from: 15) == [.tooHigh(bpm: 185)])
    }

    @Test func cooldownAfterAnAlert() {
        var analyzer = HeartRateAnalyzer()
        let findings = feed(Array(repeating: 190, count: 80), into: &analyzer)   // 0...395 s
        let alerts = findings.indices.filter { findings[$0].isAlert }
        #expect(alerts == [3, 63], "one alert, then the next only after 5 minutes")
    }

    @Test func windowKeepsSixtySeconds() {
        var analyzer = HeartRateAnalyzer()
        _ = feed(Array(repeating: 70, count: 30), into: &analyzer)
        #expect(analyzer.samples.count == 12)
    }
}

// MARK: - Fall detection

private let g = FallDetector.gravity

/// Samples at 50 Hz from `start` for `seconds`, with magnitude from `value(t)` along one axis.
private func trace(from start: TimeInterval, seconds: TimeInterval, _ value: (TimeInterval) -> Double) -> [AccelerationSample] {
    stride(from: 0.0, to: seconds, by: 0.02).map { t in AccelerationSample(x: 0, y: 0, z: value(t), time: start + t) }
}

private func detections(_ samples: [AccelerationSample]) -> [TimeInterval] {
    var detector = FallDetector()
    return samples.filter { detector.ingest($0) }.map(\.time)
}

@Suite struct Falls {
    @Test func fallThenLyingStillIsDetectedOnce() {
        let samples = trace(from: 0, seconds: 2) { g + sin($0 * 9) * 2.5 }      // walking
            + trace(from: 2, seconds: 0.3) { _ in 1.0 }                              // free fall
            + [AccelerationSample(x: 20, y: 10, z: 28, time: 2.3)]                   // impact, 35.8 m/s²
            + trace(from: 2.32, seconds: 0.6) { g + sin($0 * 40) * 6 }               // bounce
            + trace(from: 2.92, seconds: 8) { g + sin($0 * 3) * 0.3 }               // lying still
        let hits = detections(samples)
        #expect(hits.count == 1)
        #expect(abs(hits[0] - 5.92) < 0.03, "3 s after the stillness began")
    }

    @Test func droppedThenPickedUpIsNotAFall() {
        let samples = [AccelerationSample(x: 0, y: 0, z: 30, time: 0)]               // hits the floor
            + trace(from: 0.02, seconds: 1.5) { _ in g }                             // lies there
            + trace(from: 1.52, seconds: 6) { g + sin($0 * 7) * 4 }                 // picked up and handled
        #expect(detections(samples).isEmpty)
    }

    @Test func runningIsNotAFall() {
        // Footfalls over 25 m/s² every 0.35 s with motion in between.
        let samples = trace(from: 0, seconds: 30) { t in
            let phase = t.truncatingRemainder(dividingBy: 0.35)
            return phase < 0.02 ? 27 : g + sin(t * 18) * 5
        }
        #expect(detections(samples).isEmpty)
    }

    @Test func walkingWithThePhoneInAPocketIsNotAFall() {
        let samples = trace(from: 0, seconds: 60) { t in g + sin(t * 11) * 3.5 + sin(t * 3) * 1.2 }
        #expect(detections(samples).isEmpty)
    }

    @Test func sittingDownHardIsNotAnImpact() {
        let samples = trace(from: 0, seconds: 1) { _ in g } + [AccelerationSample(x: 0, y: 0, z: 22, time: 1)]
            + trace(from: 1.02, seconds: 6) { _ in g }
        #expect(detections(samples).isEmpty)
    }

    @Test func stillnessMustBeContinuous() {
        // Android fired on one low sample 3 s after the impact.
        let samples = [AccelerationSample(x: 0, y: 0, z: 30, time: 0)]
            + trace(from: 0.02, seconds: 2.9) { g + sin($0 * 9) * 5 }
            + trace(from: 2.92, seconds: 0.2) { _ in g }
            + trace(from: 3.12, seconds: 3) { g + sin($0 * 9) * 5 }
        #expect(detections(samples).isEmpty)
    }

    @Test func aSensorGapRestartsTheStillRun() {
        let samples = [AccelerationSample(x: 0, y: 0, z: 30, time: 0)]
            + trace(from: 0.02, seconds: 2) { _ in g }
            + trace(from: 3.0, seconds: 2.5) { _ in g }                              // 0.98 s gap
        #expect(detections(samples).isEmpty)
    }

    @Test func impactBeforeSuspensionCannotTriggerAfterLongGapOfStillSamples() {
        // The phone was suspended between the impact and the end of its stillness; hours later it rests on a desk.
        let samples = [AccelerationSample(x: 0, y: 0, z: 30, time: 0)]
            + trace(from: 0.02, seconds: 1) { _ in g }
            + trace(from: 3600, seconds: 10) { _ in g }
        #expect(detections(samples).isEmpty)
    }

    @Test func aClockThatRunsBackwardsEndsTheCandidate() {
        let samples = [AccelerationSample(x: 0, y: 0, z: 30, time: 100)]
            + trace(from: 0, seconds: 10) { _ in g }
        #expect(detections(samples).isEmpty)
    }

    @Test func aPhoneAtRestIsStillNotFalling() {
        // Android V2: a resting phone reads ~9.81 and its raw check never saw stillness.
        #expect(abs(AccelerationSample(x: 0, y: 0, z: g, time: 0).magnitude - g) < FallDetector.stillness)
    }
}
