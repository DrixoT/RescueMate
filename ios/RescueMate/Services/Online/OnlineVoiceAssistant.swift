import AVFAudio
import Combine
import ElevenLabs
import Foundation
import os
import RescueMateCore
import UIKit

/// The ElevenLabs conversational agent. The conversation token comes from the `getConversationToken` callable,
/// so neither an API key nor the agent id is in the app. The session ends, and the microphone is released,
/// on `stop`, on any error and when the app leaves the screen.
final class OnlineVoiceAssistant: VoiceAssistant {
    nonisolated private struct Token: Decodable, Sendable { var token: String }

    private let backend = Backend()
    private let client = ConversationClient()
    private let state = Broadcast<VoiceState>(.idle)
    private let level = Broadcast<Double>(0)
    private let lines = Broadcast<TranscriptLine>(replaysLatest: false)
    private let meter: LevelMeter
    private var subscriptions: Set<AnyCancellable> = []
    private var lineIDs: [String: Int] = [:]
    private var sent: [Int: String] = [:]
    private var isActive = false

    init() {
        let level = level
        meter = LevelMeter { level.send($0) }
        client.addAgentAudioObserver(meter)
        client.addMicAudioObserver(meter)
        Publishers.CombineLatest(client.$state, client.$agentState)
            .sink { [weak self] pair in self?.apply(pair.0, pair.1) }
            .store(in: &subscriptions)
        client.$chatHistory
            .sink { [weak self] in self?.publish($0) }
            .store(in: &subscriptions)
        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [weak self] _ in Task { await self?.stop() } }
            .store(in: &subscriptions)
    }

    func start() async throws {
        guard AVAudioApplication.shared.recordPermission != .denied else { throw VoiceAssistantError.microphoneDenied }
        isActive = true
        state.send(.connecting)
        do {
            // Relay only: no Local Network prompt in the middle of a conversation.
            _ = try await client.startVoiceConversation(.conversationToken { [backend] in
                let reply: Token = try await backend.call("getConversationToken", Empty())
                return reply.token
            }, config: ConversationConfig(networkConfiguration: WebRTCConfiguration(strategy: .relayOnly)))
        } catch {
            await stop()
            throw Self.failure(error)
        }
    }

    func stop() async {
        isActive = false
        await client.endConversation()
        level.send(0)
        state.send(.idle)
    }

    func send(text: String) async throws {
        do { try await client.sendMessage(text) } catch { throw Self.failure(error) }
    }

    func states() -> AsyncStream<VoiceState> { state.stream() }
    func audioLevels() -> AsyncStream<Double> { level.stream() }
    func transcript() -> AsyncStream<TranscriptLine> { lines.stream() }
    func modes() -> AsyncStream<AssistantMode> { AsyncStream { $0.yield(.online) } }

    private func apply(_ conversation: ConversationState, _ agent: AgentState) {
        switch conversation {
        case .idle: break
        case .connecting: state.send(.connecting)
        case .connected:
            switch agent {
            case .listening: state.send(.listening)
            case .speaking: state.send(.speaking)
            case .thinking: state.send(.connecting) // `VoiceState` has no thinking yet.
            }
        case .ended, .error:
            if case .error(let error) = conversation {
                Logger(subsystem: "com.drixot.rescuemate.ios", category: "assistant")
                    .error("Online assistant ended with an error: \(String(describing: Self.kind(error)), privacy: .public)")
            }
            guard isActive else { return }
            Task { await stop() }
        }
    }

    /// Each message keeps one line id, so a streamed reply updates its line in place.
    private func publish(_ history: [any ChatHistoryItem]) {
        for message in history.compactMap(\.message) where !message.content.isEmpty {
            let id = lineIDs[message.id] ?? {
                let next = lineIDs.count + 1
                lineIDs[message.id] = next
                return next
            }()
            guard sent[id] != message.content else { continue }
            sent[id] = message.content
            lines.send(TranscriptLine(id: id, speaker: message.role == .user ? .person : .assistant,
                                      text: message.content))
        }
    }

    private static func failure(_ error: any Error) -> any Error {
        if error is AlertDispatchError || error is NotReady { return error }
        if case .microphoneFailed = error as? ConversationError { return VoiceAssistantError.audioUnavailable }
        return ServiceUnavailable(message: "The online assistant couldn't connect. Try again, or talk on this iPhone.")
    }

    /// The error's case only: its text can carry what the person said.
    private static func kind(_ error: ConversationError) -> String {
        switch error {
        case .authenticationFailed: "authenticationFailed"
        case .connectionFailed: "connectionFailed"
        case .microphoneFailed: "microphoneFailed"
        case .notConnected: "notConnected"
        case .serverError: "serverError"
        }
    }
}

/// Turns audio buffers into a 0...1 level, sent to the main actor at most 30 times a second.
nonisolated private final class LevelMeter: ConversationAudioObserver, @unchecked Sendable {
    // ponytail: unsynchronised timestamp; the audio callback is serial, so the worst case is one extra update.
    private var lastSent = Date.distantPast
    private let onLevel: @MainActor @Sendable (Double) -> Void

    init(_ onLevel: @escaping @MainActor @Sendable (Double) -> Void) {
        self.onLevel = onLevel
    }

    func didReceive(_ buffer: AVAudioPCMBuffer) {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
        let now = Date()
        guard now.timeIntervalSince(lastSent) > 1.0 / 30 else { return }
        lastSent = now
        var sum: Float = 0
        for index in 0..<Int(buffer.frameLength) { sum += samples[index] * samples[index] }
        let rms = (sum / Float(buffer.frameLength)).squareRoot()
        let value = min(1, Double(rms) * 4)
        Task { @MainActor [onLevel] in onLevel(value) }
    }
}
