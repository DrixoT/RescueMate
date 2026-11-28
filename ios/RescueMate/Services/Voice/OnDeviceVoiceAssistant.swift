import AVFoundation
import Foundation
import FoundationModels
import RescueMateCore
import Speech

/// The assistant that works with no network: speech is recognised on this iPhone, replies come from Apple's
/// on-device language model (or, where that cannot run, a short fixed script), and the voice is the system's.
/// Nothing leaves the phone, nothing is written to disk, nothing is logged.
///
/// It has no way to start, cancel or change an emergency. Its one safety rule is deterministic: when the
/// person's words sound life-threatening it tells them to call the local emergency number before anything
/// the model says.
final class OnDeviceVoiceAssistant: VoiceAssistant {
    private enum Phase { case idle, starting, listening, thinking, speaking }

    private let emergencyNumber: String
    private let audio = VoiceAudio()
    private let recognizer: SFSpeechRecognizer?

    private let state = Broadcast<VoiceState>(.idle)
    private let level = Broadcast<Double>(0)
    private let lines = Broadcast<TranscriptLine>(replaysLatest: false)
    private let mode = Broadcast<AssistantMode>(.onDevice)

    private var phase = Phase.idle {
        didSet { if phase != oldValue { publishState() } }
    }
    /// The microphone is part of this conversation (set by `start`, cleared by `stop`).
    private var isListeningSession = false
    private var nextLineID = 0
    private var smoothedLevel = 0.0

    // The utterance being recognised.
    private var recognition: SFSpeechRecognitionTask?
    private var utterance = 0
    private var utteranceStartedAt = Date.distantPast
    private var utteranceText = ""
    private var utteranceLineID: Int?
    private var endpointer = Endpointer()
    private var quickFailures = 0

    // The reply being generated and spoken.
    private var reply: Task<Void, Never>?
    private var isGenerating = false
    private var modelSession: LanguageModelSession?
    private var scriptTurn = 0

    init(emergencyNumber: String = EmergencyNumber.local) {
        self.emergencyNumber = emergencyNumber
        recognizer = SFSpeechRecognizer(locale: Locale.current)
        #if DEBUG
        VoiceLogic.selfCheck()
        #endif
        audio.onMicLevel = { [weak self] in self?.micLevel($0) }
        audio.onSpeechLevel = { [weak self] in self?.speechLevel($0) }
        audio.onSpeechFinished = { [weak self] in self?.speechFinished() }
        audio.onInterrupted = { [weak self] in self?.teardown() }
    }

    /// Why replies come from the fixed script instead of the language model, in words the person can act on;
    /// `nil` when the model is available.
    static var scriptedReason: String? {
        switch SystemLanguageModel.default.availability {
        case .available:
            nil
        case .unavailable(.appleIntelligenceNotEnabled):
            "Turn on Apple Intelligence in Settings for fuller answers. Until then you'll hear short, safe prompts."
        case .unavailable(.modelNotReady):
            "The full assistant is still getting ready on this iPhone. Until then you'll hear short, safe prompts."
        case .unavailable:
            "This iPhone can't run the full assistant, so you'll hear short, safe prompts instead."
        }
    }

    // MARK: VoiceAssistant

    func start() async throws {
        guard !isListeningSession else { return }
        interruptSpeech()
        endUtterance()
        phase = .starting
        do {
            try await requestAccess()
            // Stopped while the permission prompts were up.
            guard phase == .starting else { return }
            try audio.start(input: true)
        } catch {
            phase = .idle
            throw error
        }
        isListeningSession = true
        quickFailures = 0
        if Self.scriptedReason == nil { languageSession().prewarm() }
        if nextLineID == 0 {
            say(CompanionScript.greeting)
        } else {
            phase = .listening
            beginUtterance()
        }
    }

    func stop() async {
        teardown()
    }

    func send(text: String) async throws {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        interruptSpeech()
        endUtterance()
        if !audio.isRunning { try audio.start(input: false) }
        emit(.person, text)
        respond(to: text)
    }

    func states() -> AsyncStream<VoiceState> { state.stream() }
    func audioLevels() -> AsyncStream<Double> { level.stream() }
    func transcript() -> AsyncStream<TranscriptLine> { lines.stream() }
    func modes() -> AsyncStream<AssistantMode> { mode.stream() }

    // MARK: Session

    private func requestAccess() async throws {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: break
        case .denied: throw VoiceAssistantError.microphoneDenied
        default:
            guard await AVAudioApplication.requestRecordPermission() else { throw VoiceAssistantError.microphoneDenied }
        }
        var status = SFSpeechRecognizer.authorizationStatus()
        if status == .notDetermined { status = await Self.requestSpeechAuthorization() }
        guard status == .authorized else { throw VoiceAssistantError.speechRecognitionDenied }
        guard let recognizer, recognizer.supportsOnDeviceRecognition else { throw VoiceAssistantError.speechUnavailable }
    }

    nonisolated private static func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
    }

    private func teardown() {
        reply?.cancel()
        reply = nil
        isGenerating = false
        endUtterance()
        audio.stop()
        isListeningSession = false
        smoothedLevel = 0
        level.send(0)
        phase = .idle
    }

    private func publishState() {
        switch phase {
        case .idle: state.send(.idle)
        case .starting, .thinking: state.send(.connecting)
        case .listening: state.send(.listening)
        case .speaking: state.send(.speaking)
        }
        if phase == .thinking || phase == .idle {
            smoothedLevel = 0
            level.send(0)
        }
    }

    // MARK: Listening

    private func beginUtterance() {
        endUtterance()
        guard isListeningSession, let recognizer else { return }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.taskHint = .dictation
        utterance += 1
        utteranceStartedAt = .now
        endpointer = Endpointer()
        audio.route(to: request)
        recognition = recognizer.recognitionTask(with: request, resultHandler: Self.resultHandler(utterance) { [weak self] id, text, isFinal, failed in
            self?.recognized(utterance: id, text: text, isFinal: isFinal, failed: failed)
        })
    }

    /// Builds the recognition callback outside the main actor: the recogniser calls it on its own queue.
    nonisolated private static func resultHandler(
        _ id: Int,
        deliver: @escaping @MainActor (Int, String?, Bool, Bool) -> Void
    ) -> (SFSpeechRecognitionResult?, (any Error)?) -> Void {
        { result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let failed = error != nil
            Task { @MainActor in deliver(id, text, isFinal, failed) }
        }
    }

    private func endUtterance() {
        utterance += 1
        recognition?.cancel()
        recognition = nil
        audio.route(to: nil)
        utteranceText = ""
        utteranceLineID = nil
    }

    private func recognized(utterance id: Int, text: String?, isFinal: Bool, failed: Bool) {
        guard id == utterance, isListeningSession else { return }
        if let text, !text.isEmpty, text != utteranceText {
            if phase == .speaking {
                // Two words over the assistant's voice (echo already cancelled) means the person is talking.
                guard SpokenText.wordCount(text) >= 2 else { return }
                interruptSpeech()
                phase = .listening
            }
            guard phase == .listening else { return }
            quickFailures = 0
            utteranceText = text
            endpointer.textChanged(at: Date.now.timeIntervalSinceReferenceDate)
            if let utteranceLineID {
                lines.send(TranscriptLine(id: utteranceLineID, speaker: .person, text: text))
            } else {
                utteranceLineID = emit(.person, text)
            }
        }
        if isFinal && !utteranceText.isEmpty {
            finishUtterance()
        } else if failed || isFinal {
            // The recogniser gave up (a long silence, or its time limit). Start a fresh utterance, unless it
            // keeps failing at once, which means it cannot work here.
            if Date.now.timeIntervalSince(utteranceStartedAt) < 1 { quickFailures += 1 }
            if quickFailures >= 3 { teardown() } else if phase == .listening || phase == .speaking { beginUtterance() }
        }
    }

    private func finishUtterance() {
        let text = utteranceText
        endUtterance()
        respond(to: text)
    }

    private func micLevel(_ sample: Double) {
        guard phase == .listening else { return }
        publish(sample)
        let now = Date.now.timeIntervalSinceReferenceDate
        endpointer.level(sample, at: now)
        if !utteranceText.isEmpty && endpointer.isComplete(at: now) { finishUtterance() }
    }

    private func speechLevel(_ sample: Double) {
        guard phase == .speaking else { return }
        publish(sample)
    }

    private func publish(_ sample: Double) {
        smoothedLevel = VoiceLevel.smooth(smoothedLevel, toward: sample)
        level.send(smoothedLevel)
    }

    // MARK: Replying

    private func respond(to text: String) {
        let previous = reply
        previous?.cancel()
        phase = .thinking
        isGenerating = true
        reply = Task { [weak self] in
            await previous?.value
            await self?.generateReply(to: text)
        }
    }

    private func generateReply(to text: String) async {
        let urgent = RedFlags.matches(text)
        if urgent { say(CompanionScript.urgent(emergencyNumber)) }

        if Self.scriptedReason == nil, let reply = await modelReply(to: text) {
            guard !Task.isCancelled else { return }
            if reply.isEmpty { say(CompanionScript.reply(turn: scriptTurn, urgent: urgent, number: emergencyNumber)) }
        } else if !Task.isCancelled {
            say(CompanionScript.reply(turn: scriptTurn, urgent: urgent, number: emergencyNumber))
            scriptTurn += 1
        }
        guard !Task.isCancelled else { return }
        isGenerating = false
        if !audio.isSpeaking { speechFinished() }
    }

    /// Streams the model's reply into one transcript line and speaks each sentence as it completes. Returns
    /// what was said, or `nil` when the model failed and nothing was said.
    private func modelReply(to text: String) async -> String? {
        let session = languageSession()
        let options = GenerationOptions(temperature: 0.3, maximumResponseTokens: 160)
        var lineID: Int?
        var reply = ""
        var spoken = 0
        do {
            for try await snapshot in session.streamResponse(to: text, options: options) {
                guard !Task.isCancelled else { return reply }
                reply = SpokenText.cleaned(snapshot.content)
                if let lineID {
                    lines.send(TranscriptLine(id: lineID, speaker: .assistant, text: reply))
                } else if !reply.isEmpty {
                    lineID = emit(.assistant, reply)
                }
                if let end = SpokenText.sentenceEnd(in: reply, after: spoken) {
                    speak(String(Array(reply)[spoken..<end]))
                    spoken = end
                }
            }
        } catch {
            // A full context window starts a fresh conversation next time; any failure falls back to the script.
            modelSession = nil
            if reply.isEmpty { return nil }
        }
        let rest = String(Array(reply)[min(spoken, reply.count)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        if !rest.isEmpty && !Task.isCancelled { speak(rest) }
        return reply
    }

    private func languageSession() -> LanguageModelSession {
        if let modelSession { return modelSession }
        let session = LanguageModelSession(instructions: CompanionScript.instructions(number: emergencyNumber))
        modelSession = session
        return session
    }

    /// Adds a whole line to the transcript and speaks it.
    private func say(_ text: String) {
        emit(.assistant, text)
        speak(text)
    }

    private func speak(_ text: String) {
        if phase != .speaking {
            phase = .speaking
            // Listen while speaking, so the person can talk over the assistant.
            if isListeningSession { beginUtterance() }
        }
        audio.speak(text)
    }

    private func interruptSpeech() {
        guard phase == .speaking || phase == .thinking else { return }
        reply?.cancel()
        reply = nil
        isGenerating = false
        audio.stopSpeaking()
    }

    private func speechFinished() {
        guard !isGenerating, phase == .speaking || phase == .thinking else { return }
        if isListeningSession {
            phase = .listening
            // A fresh utterance, so stray words caught under the assistant's voice don't lead the next one.
            beginUtterance()
        } else {
            audio.stop()
            phase = .idle
        }
    }

    @discardableResult
    private func emit(_ speaker: TranscriptLine.Speaker, _ text: String) -> Int {
        nextLineID += 1
        lines.send(TranscriptLine(id: nextLineID, speaker: speaker, text: text))
        return nextLineID
    }
}
