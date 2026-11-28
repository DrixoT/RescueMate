import AVFoundation
import Speech

/// The microphone, the voice and the audio session for the on-device assistant. One `AVAudioEngine` carries
/// both: the input tap feeds speech recognition and the level meter, and the synthesiser's audio is rendered
/// into buffers and played through a player node, so its real output level can drive the Eclipse and voice
/// processing can cancel it from the microphone (which is what lets the person talk over the assistant).
final class VoiceAudio {
    var onMicLevel: (Double) -> Void = { _ in }
    var onSpeechLevel: (Double) -> Void = { _ in }
    /// Everything queued with `speak` has been heard.
    var onSpeechFinished: () -> Void = {}
    /// A phone call, Siri, or the hardware going away ended the audio; the session cannot continue.
    var onInterrupted: () -> Void = {}

    private(set) var isRunning = false
    private(set) var hasInput = false
    /// Speech is queued or still playing.
    var isSpeaking: Bool { sink.isSpeaking }

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let synthesizer = AVSpeechSynthesizer()
    private let voice: AVSpeechSynthesisVoice?
    private let speechFormat: AVAudioFormat
    private let sink: AudioSink
    private var observers: [NSObjectProtocol] = []

    init() {
        let language = AVSpeechSynthesisVoice.currentLanguageCode()
        // The best installed voice for the person's language: premium or enhanced when they downloaded one.
        voice = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language == language }
            .max { $0.quality.rawValue < $1.quality.rawValue }
            ?? AVSpeechSynthesisVoice(language: language)
        let rate = voice?.audioFileSettings[AVSampleRateKey] as? Double ?? 22_050
        speechFormat = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        sink = AudioSink(player: player, format: speechFormat)
        engine.attach(player)

        sink.onMicLevel = { [weak self] level in self?.onMicLevel(level) }
        sink.onSpeechLevel = { [weak self] level in self?.onSpeechLevel(level) }
        sink.onSpeechFinished = { [weak self] in self?.onSpeechFinished() }
        observe()
    }

    isolated deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    /// Starts audio. With `input`, the microphone too; the caller has checked permission.
    func start(input: Bool) throws {
        if isRunning && hasInput == input { return }
        if isRunning {
            stopSpeaking()
            teardownEngine()
        }
        do {
            let session = AVAudioSession.sharedInstance()
            // `.playAndRecord` plays with the silent switch on; `.voiceChat` adds echo cancellation.
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
            try session.setActive(true)
            try buildGraph(input: input)
        } catch {
            stop()
            throw VoiceAssistantError.audioUnavailable
        }
    }

    /// Stops everything and gives the microphone and the audio session back.
    func stop() {
        stopSpeaking()
        teardownEngine()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Where microphone audio goes until the next call: one recognition request per utterance.
    func route(to request: SFSpeechAudioBufferRecognitionRequest?) {
        sink.setRequest(request)
    }

    func speak(_ text: String) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.prefersAssistiveTechnologySettings = true
        sink.utteranceQueued()
        synthesizer.write(utterance, toBufferCallback: sink.synthesisCallback())
    }

    func stopSpeaking() {
        sink.cancelSpeech()
        synthesizer.stopSpeaking(at: .immediate)
        player.stop()
        if isRunning { player.play() }
    }

    private func buildGraph(input: Bool) throws {
        if input {
            let inputNode = engine.inputNode
            try inputNode.setVoiceProcessingEnabled(true)
            let format = inputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { throw VoiceAssistantError.audioUnavailable }
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: format, block: sink.micTap())
        }
        engine.connect(player, to: engine.mainMixerNode, format: speechFormat)
        player.installTap(onBus: 0, bufferSize: 1024, format: speechFormat, block: sink.speechTap())
        engine.prepare()
        try engine.start()
        player.play()
        isRunning = true
        hasInput = input
    }

    private func teardownEngine() {
        guard isRunning else { return }
        if hasInput { engine.inputNode.removeTap(onBus: 0) }
        player.removeTap(onBus: 0)
        player.stop()
        engine.stop()
        sink.setRequest(nil)
        isRunning = false
        hasInput = false
    }

    private func observe() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let began = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue
            MainActor.assumeIsolated {
                guard began, let self, self.isRunning else { return }
                self.onInterrupted()
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isRunning else { return }
                self.onInterrupted()
            }
        })
        // A route change (headphones in or out, a Bluetooth headset) stops the engine and changes the input
        // format; rebuild the graph on the new route instead of ending the conversation.
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isRunning else { return }
                let input = self.hasInput
                self.stopSpeaking()
                self.teardownEngine()
                do { try self.buildGraph(input: input) } catch { self.onInterrupted() }
            }
        })
    }
}

/// The part of the audio path that runs on the audio threads. Its state is guarded by `lock`, and it reports
/// back to the main actor, so the closures it hands to AVFoundation never touch main-actor state.
nonisolated private final class AudioSink: @unchecked Sendable {
    var onMicLevel: @MainActor (Double) -> Void = { _ in }
    var onSpeechLevel: @MainActor (Double) -> Void = { _ in }
    var onSpeechFinished: @MainActor () -> Void = {}

    private let lock = NSLock()
    private let player: AVAudioPlayerNode
    private let format: AVAudioFormat
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var converter: AVAudioConverter?
    // Speech in flight. `epoch` changes on every cancel, so late callbacks from stopped speech are ignored.
    private var epoch = 0
    private var queuedUtterances = 0
    private var scheduledBuffers = 0

    init(player: AVAudioPlayerNode, format: AVAudioFormat) {
        self.player = player
        self.format = format
    }

    func setRequest(_ newRequest: SFSpeechAudioBufferRecognitionRequest?) {
        lock.withLock {
            request?.endAudio()
            request = newRequest
        }
    }

    func micTap() -> AVAudioNodeTapBlock {
        { [self] buffer, _ in
            lock.withLock { request?.append(buffer) }
            report(Self.rms(buffer), to: onMicLevel)
        }
    }

    func speechTap() -> AVAudioNodeTapBlock {
        { [self] buffer, _ in report(Self.rms(buffer), to: onSpeechLevel) }
    }

    var isSpeaking: Bool {
        lock.withLock { queuedUtterances > 0 || scheduledBuffers > 0 }
    }

    func utteranceQueued() {
        lock.withLock { queuedUtterances += 1 }
    }

    func cancelSpeech() {
        lock.withLock {
            epoch += 1
            queuedUtterances = 0
            scheduledBuffers = 0
        }
    }

    func synthesisCallback() -> AVSpeechSynthesizer.BufferCallback {
        let current = lock.withLock { epoch }
        return { [self] buffer in
            guard let pcm = buffer as? AVAudioPCMBuffer else { return }
            if pcm.frameLength == 0 {
                // The synthesiser marks the end of an utterance with an empty buffer.
                lock.withLock { if current == epoch { queuedUtterances -= 1 } }
                finishIfIdle(current)
                return
            }
            guard let playable = convert(pcm) else { return }
            let isCurrent = lock.withLock {
                guard current == epoch else { return false }
                scheduledBuffers += 1
                return true
            }
            guard isCurrent else { return }
            player.scheduleBuffer(playable, completionCallbackType: .dataPlayedBack) { [self] _ in
                lock.withLock { if current == epoch { scheduledBuffers -= 1 } }
                finishIfIdle(current)
            }
        }
    }

    private func finishIfIdle(_ current: Int) {
        let idle = lock.withLock { current == epoch && queuedUtterances <= 0 && scheduledBuffers <= 0 }
        guard idle else { return }
        let finished = onSpeechFinished
        Task { @MainActor in finished() }
    }

    /// The synthesiser's buffers come in the voice's own format (often 16-bit); the player needs float.
    private func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if buffer.format == format { return buffer }
        let converter = lock.withLock {
            if self.converter?.inputFormat != buffer.format { self.converter = AVAudioConverter(from: buffer.format, to: format) }
            return self.converter
        }
        guard let converter else { return nil }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var consumed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if consumed {
                status.pointee = .noDataNow
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil && output.frameLength > 0 ? output : nil
    }

    private func report(_ rms: Float, to handler: @escaping @MainActor (Double) -> Void) {
        let level = VoiceLevel.level(rms: rms)
        Task { @MainActor in handler(level) }
    }

    private static func rms(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        let count = Int(buffer.frameLength)
        var sum: Float = 0
        for index in 0..<count { sum += samples[index] * samples[index] }
        return (sum / Float(count)).squareRoot()
    }
}
