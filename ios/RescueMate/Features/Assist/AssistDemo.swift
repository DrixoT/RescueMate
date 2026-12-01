#if DEBUG
import RescueMateCore
import SwiftUI

/// Assist screen states for screenshots and previews, Debug builds only. `-screen assist` starts the preview
/// assistant's scripted exchange; add `-assist <state>` to open one of these instead.
enum AssistDemo: String, CaseIterable {
    /// First use: nothing said yet, on-device mode.
    case intro
    /// First use in online mode: the card says the voice is sent to answer.
    case introOnline = "intro-online"
    /// Microphone permission denied.
    case denied
    /// On-device mode on a phone that cannot run the language model.
    case scripted
    /// The conversation stopped mid-session (a call took the microphone).
    case stopped
    /// A long conversation, with the person's words still being recognised.
    case long

    static var launched: AssistDemo? {
        argument(after: "-assist").flatMap(AssistDemo.init(rawValue:))
    }

    static var autoStartsWithScreen: Bool { argument(after: "-screen") == DemoScreen.assist.rawValue }

    private static func argument(after flag: String) -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }

    var autoStarts: Bool { self != .intro && self != .introOnline }

    var scriptedReason: String? {
        self == .scripted
            ? "This iPhone can't run the full assistant, so you'll hear short, safe prompts instead."
            : nil
    }

    func assistant() -> any VoiceAssistant {
        switch self {
        case .intro:
            StubAssistant(mode: .onDevice)
        case .introOnline:
            StubAssistant(mode: .online)
        case .denied:
            StubAssistant(mode: .onDevice, startError: VoiceAssistantError.microphoneDenied)
        case .scripted:
            StubAssistant(mode: .onDevice, lines: [
                (.assistant, CompanionScript.greeting),
                (.person, "I fell off my bike and my knee is bleeding."),
                (.assistant, CompanionScript.reply(turn: 0, urgent: false, number: EmergencyNumber.local)),
            ], live: .listening)
        case .stopped:
            StubAssistant(mode: .onDevice, lines: [
                (.assistant, CompanionScript.greeting),
                (.person, "My friend fainted but she's awake now."),
                (.assistant, "Help her lie down with her legs raised a little. Is she breathing normally?"),
            ], live: .listening, stopsAfter: .seconds(1.2))
        case .long:
            StubAssistant(mode: .online, lines: Self.longConversation, live: .listening, level: 0.38)
        }
    }

    private static let longConversation: [(TranscriptLine.Speaker, String)] = [
        (.assistant, "I'm here. Tell me what's happening."),
        (.person, "My mum slipped in the kitchen. She's sitting on the floor."),
        (.assistant, "Thank you. Stay with her and keep her still for now. Is she awake and talking to you?"),
        (.person, "Yes, she's talking. She says her wrist hurts a lot."),
        (.assistant, "Good that she's talking. Ask her not to move the wrist. Can you see any swelling or an odd shape?"),
        (.person, "It's swelling up and it looks a bit bent."),
        (.assistant, "Support it in the position she finds most comfortable, with a cushion or a folded towel underneath."),
        (.person, "Okay, I've put a cushion under it."),
        (.assistant, "Well done. A cold pack wrapped in a cloth can help with the swelling. Did she hit her head when she fell?"),
        (.person, "She says no, just her hand and her hip."),
        (.assistant, "Okay. A bent wrist needs to be seen today. Can someone drive her to urgent care, or would you like to call for help?"),
        (.person, "I can drive her. And now she's saying her hip feels"),
    ]
}

/// A `VoiceAssistant` that sits in one state, for screens the preview assistant's script does not reach.
private final class StubAssistant: VoiceAssistant {
    private let mode: AssistantMode
    private let initialLines: [TranscriptLine]
    private let live: VoiceState
    private let startError: (any Error)?
    private let stopsAfter: Duration?
    private let state = Broadcast<VoiceState>(.idle)
    private let level: Broadcast<Double>
    private let lines = Broadcast<TranscriptLine>(replaysLatest: false)

    init(
        mode: AssistantMode,
        lines: [(TranscriptLine.Speaker, String)] = [],
        live: VoiceState = .listening,
        level: Double = 0,
        startError: (any Error)? = nil,
        stopsAfter: Duration? = nil
    ) {
        self.mode = mode
        initialLines = lines.enumerated().map { TranscriptLine(id: $0.offset + 1, speaker: $0.element.0, text: $0.element.1) }
        self.live = live
        self.level = Broadcast(level)
        self.startError = startError
        self.stopsAfter = stopsAfter
    }

    func start() async throws {
        state.send(.connecting)
        try await Task.sleep(for: .milliseconds(300))
        if let startError {
            state.send(.idle)
            throw startError
        }
        state.send(live)
        if let stopsAfter {
            Task {
                try? await Task.sleep(for: stopsAfter)
                self.level.send(0)
                self.state.send(.idle)
            }
        }
    }

    func stop() async { state.send(.idle) }

    func send(text: String) async throws {
        lines.send(TranscriptLine(id: initialLines.count + 100, speaker: .person, text: text))
    }

    func states() -> AsyncStream<VoiceState> { state.stream() }
    func audioLevels() -> AsyncStream<Double> { level.stream() }
    func modes() -> AsyncStream<AssistantMode> { AsyncStream { $0.yield(mode) } }

    func transcript() -> AsyncStream<TranscriptLine> {
        let live = lines.stream()
        let initial = initialLines
        return AsyncStream { continuation in
            for line in initial { continuation.yield(line) }
            let task = Task {
                for await line in live { continuation.yield(line) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

private func demoScreen(_ demo: AssistDemo) -> some View {
    AssistScreen(assistant: demo.assistant(), autoStart: demo.autoStarts, scriptedReason: { demo.scriptedReason })
        .previewApp()
}

#Preview("Scripted exchange") { AssistScreen(assistant: PreviewVoiceAssistant(), autoStart: true).previewApp() }
#Preview("First use") { demoScreen(.intro) }
#Preview("Microphone denied") { demoScreen(.denied) }
#Preview("Scripted companion") { demoScreen(.scripted) }
#Preview("Stopped mid-session") { demoScreen(.stopped) }
#Preview("Long conversation") { demoScreen(.long) }
#endif
