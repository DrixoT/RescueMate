import AVFoundation
import Foundation

/// Synthesises a rising per-second countdown tone with no bundled audio asset.
/// Plays through the iPhone silent switch via `.playback`, starts quiet out of respect for
/// public spaces, rises smoothly over the countdown, and stops instantly on cancellation.
@MainActor
final class EmergencyAlarmAudio {
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var format: AVAudioFormat?
    private var isSessionActive = false

    private static let sampleRate: Double = 44_100

    /// Plays one short harmonic pulse scaled by elapsed progress through the countdown.
    func tick(remaining: Int, total: Int) {
        guard remaining > 0 else { return }
        let safeTotal = max(1, total)
        let elapsed = min(max(Double(safeTotal - remaining) / Double(safeTotal), 0), 1)
        let isFinalTen = remaining <= Metrics.countdownUrgentThreshold

        // Start very quiet in public, rising smoothly to unmistakable urgency in the final 10 seconds.
        let baseGain: Float = 0.08 + Float(elapsed * elapsed) * 0.44
        let gain: Float = isFinalTen ? min(0.72, baseGain + 0.16) : baseGain

        guard prepareEngineIfNeeded(), let player, let format else { return }
        guard let buffer = makePulseBuffer(format: format, gain: gain, isFinalTen: isFinalTen) else { return }

        player.scheduleBuffer(buffer, at: nil, options: .interrupts)
        if !player.isPlaying {
            player.play()
        }
    }

    /// Stops all sound immediately and releases the audio session cleanly.
    func stop() {
        player?.stop()
        engine?.stop()
        player = nil
        engine = nil
        format = nil

        if isSessionActive {
            isSessionActive = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    // MARK: - Engine Setup & PCM Synthesis

    private func prepareEngineIfNeeded() -> Bool {
        if let engine, engine.isRunning, player != nil, format != nil {
            return true
        }

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            isSessionActive = true

            guard let monoFormat = AVAudioFormat(standardFormatWithSampleRate: Self.sampleRate, channels: 1) else {
                return false
            }

            let newEngine = AVAudioEngine()
            let newPlayer = AVAudioPlayerNode()
            newEngine.attach(newPlayer)
            newEngine.connect(newPlayer, to: newEngine.mainMixerNode, format: monoFormat)
            try newEngine.start()

            engine = newEngine
            player = newPlayer
            format = monoFormat
            return true
        } catch {
            stop()
            return false
        }
    }

    private func makePulseBuffer(
        format: AVAudioFormat,
        gain: Float,
        isFinalTen: Bool
    ) -> AVAudioPCMBuffer? {
        let sr = format.sampleRate
        let totalDuration: Double = isFinalTen ? 0.175 : 0.090
        let frameCount = AVAudioFrameCount(sr * totalDuration)

        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount),
              let channel = buffer.floatChannelData?[0] else {
            return nil
        }
        buffer.frameLength = frameCount

        let fundamental: Double = isFinalTen ? 698.46 : 587.33 // F5 urgent, D5 calm
        let overtone: Double = fundamental * 1.5               // warm fifth

        for index in 0..<Int(frameCount) {
            let t = Double(index) / sr
            let env: Double
            if isFinalTen {
                // Two crisp 65 ms pulses separated by a 45 ms gap.
                if t < 0.065 {
                    env = Self.hannWindow(t / 0.065)
                } else if t >= 0.110 && t < 0.175 {
                    env = Self.hannWindow((t - 0.110) / 0.065)
                } else {
                    env = 0
                }
            } else {
                env = Self.hannWindow(t / totalDuration)
            }

            let wave = sin(2.0 * .pi * fundamental * t) * 0.78
                + sin(2.0 * .pi * overtone * t) * 0.22
            channel[index] = Float(wave * env) * gain
        }

        return buffer
    }

    private static func hannWindow(_ x: Double) -> Double {
        let clamped = min(max(x, 0), 1)
        return 0.5 * (1.0 - cos(2.0 * .pi * clamped))
    }
}
