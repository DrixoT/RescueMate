import Foundation
import RescueMateCore

/// Something the Assist screen has to explain, with the one thing that fixes it.
struct AssistProblem: Equatable {
    enum Fix { case openSettings, retry }

    var title: String
    var detail: String
    var symbol: String
    var fix: Fix?

    static let stopped = AssistProblem(
        title: "The conversation stopped",
        detail: "Another app or a call may have taken the microphone. Tap the orb to start again, or type instead.",
        symbol: "waveform.slash",
        fix: .retry
    )

    init(title: String, detail: String, symbol: String, fix: Fix?) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.fix = fix
    }

    init(_ error: any Error) {
        switch error as? VoiceAssistantError {
        case .microphoneDenied:
            self.init(title: "Microphone access is off", detail: "Turn it on in Settings to talk. You can still type.",
                      symbol: "mic.slash.fill", fix: .openSettings)
        case .speechRecognitionDenied:
            self.init(title: "Speech recognition is off", detail: "Turn it on in Settings to talk. You can still type.",
                      symbol: "waveform.slash", fix: .openSettings)
        case .speechUnavailable:
            self.init(title: "Voice isn't available here",
                      detail: "This iPhone can't recognise speech in your language without a connection. Type instead.",
                      symbol: "character.bubble", fix: nil)
        case .audioUnavailable:
            self.init(title: "The microphone couldn't start",
                      detail: "Another app may be using it. Try again, or type instead.",
                      symbol: "mic.slash.fill", fix: .retry)
        case nil:
            self.init(title: "The assistant isn't available", detail: error.localizedDescription,
                      symbol: "exclamationmark.bubble", fix: nil)
        }
    }
}

/// The Assist screen's view of one `VoiceAssistant`: its streams gathered into state, and the person's intent
/// (a conversation is on or off), so an unexpected stop can be told apart from a tap on the orb.
@Observable
final class AssistModel {
    private(set) var state = VoiceState.idle
    private(set) var level = 0.0
    private(set) var lines: [TranscriptLine] = []
    private(set) var mode: AssistantMode?
    /// Why replies are scripted on this device, shown only in on-device mode.
    private(set) var scriptedReason: String?
    private(set) var problem: AssistProblem?
    /// When the current spoken conversation began; `nil` when the microphone is off.
    private(set) var sessionStart: Date?
    private(set) var isSessionOn = false

    @ObservationIgnored private let assistant: any VoiceAssistant
    @ObservationIgnored private var isStarting = false
    @ObservationIgnored private let reasonForScript: () -> String?

    init(assistant: any VoiceAssistant, scriptedReason: @escaping () -> String?) {
        self.assistant = assistant
        reasonForScript = scriptedReason
    }

    /// Follows the assistant until the caller's task is cancelled.
    func run() async {
        let states = assistant.states()
        let levels = assistant.audioLevels()
        let transcript = assistant.transcript()
        let modes = assistant.modes()
        let tasks = [
            Task { for await value in states { apply(value) } },
            Task { for await value in levels { level = value } },
            Task { for await line in transcript { apply(line) } },
            Task {
                for await value in modes {
                    mode = value
                    scriptedReason = value == .onDevice ? reasonForScript() : nil
                }
            },
        ]
        await withTaskCancellationHandler {
            for task in tasks { await task.value }
        } onCancel: {
            for task in tasks { task.cancel() }
        }
    }

    func toggle() async {
        if isSessionOn { await stop() } else { await start() }
    }

    func start() async {
        problem = nil
        isSessionOn = true
        isStarting = true
        defer { isStarting = false }
        do {
            try await assistant.start()
            if isSessionOn { sessionStart = .now }
        } catch {
            isSessionOn = false
            fail(AssistProblem(error))
        }
    }

    func stop() async {
        isSessionOn = false
        sessionStart = nil
        await assistant.stop()
    }

    func send(_ text: String) async {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if problem?.fix != .openSettings { problem = nil }
        do {
            try await assistant.send(text: text)
        } catch {
            fail(AssistProblem(error))
        }
    }

    private func apply(_ new: VoiceState) {
        if new == .idle, state != .idle, isSessionOn, !isStarting {
            isSessionOn = false
            sessionStart = nil
            fail(.stopped)
        }
        state = new
        if new == .idle { level = 0 }
    }

    private func apply(_ line: TranscriptLine) {
        if let index = lines.firstIndex(where: { $0.id == line.id }) {
            lines[index] = line
        } else {
            lines.append(line)
        }
    }

    private func fail(_ problem: AssistProblem) {
        self.problem = problem
        Haptics.shared.error()
    }
}
