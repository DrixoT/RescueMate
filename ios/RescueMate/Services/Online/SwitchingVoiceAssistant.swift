import Foundation
import RescueMateCore

/// The online assistant while the network is reachable and cloud is configured; the on-device one otherwise,
/// or when the online one cannot start. A conversation that loses the network ends, says so, and the next
/// start continues on this iPhone instead of hanging.
final class SwitchingVoiceAssistant: VoiceAssistant {
    private enum Source: String { case online, onDevice }

    private let online: (any VoiceAssistant)?
    private let onDevice: any VoiceAssistant
    private var source: Source
    private var isReachable = true

    private let state = Broadcast<VoiceState>(.idle)
    private let level = Broadcast<Double>(0)
    private let lines = Broadcast<TranscriptLine>(replaysLatest: false)
    private let mode: Broadcast<AssistantMode>
    /// Line ids per source, renumbered so the two assistants' ids never collide.
    private var lineIDs: [String: Int] = [:]
    private var subscriptions: [Task<Void, Never>] = []

    private var active: any VoiceAssistant { source == .online ? online ?? onDevice : onDevice }

    /// `online` is `nil` when this build has no cloud configuration.
    init(online: (any VoiceAssistant)?, onDevice: any VoiceAssistant, connectivity: any Connectivity) {
        self.online = online
        self.onDevice = onDevice
        source = online == nil ? .onDevice : .online
        mode = Broadcast(online == nil ? .onDevice : .online)
        if let online { follow(.online, online) }
        follow(.onDevice, onDevice)
        let reachability = connectivity.isOnline()
        subscriptions.append(Task { [weak self] in
            for await value in reachability { await self?.reachabilityChanged(value) }
        })
    }

    func start() async throws {
        use(isReachable && online != nil ? .online : .onDevice)
        guard source == .online else { return try await onDevice.start() }
        do {
            try await active.start()
        } catch where !(error is VoiceAssistantError) {
            // The online agent is down or out of sessions: carry on here rather than leave the person waiting.
            use(.onDevice)
            say("The online assistant isn't available right now, so I'm answering on this iPhone.")
            try await onDevice.start()
        }
    }

    func stop() async { await active.stop() }
    func send(text: String) async throws { try await active.send(text: text) }
    func states() -> AsyncStream<VoiceState> { state.stream() }
    func audioLevels() -> AsyncStream<Double> { level.stream() }
    func transcript() -> AsyncStream<TranscriptLine> { lines.stream() }
    func modes() -> AsyncStream<AssistantMode> { mode.stream() }

    private func reachabilityChanged(_ reachable: Bool) async {
        isReachable = reachable
        guard !reachable, source == .online, let online else { return }
        let wasTalking = state.latest != .idle
        await online.stop()
        use(.onDevice)
        if wasTalking { say("The connection dropped. Tap to keep talking on this iPhone.") }
    }

    /// Switching also resets what is shown: the old source's last state may not have arrived yet.
    private func use(_ next: Source) {
        guard next != source else { return }
        source = next
        mode.send(next == .online ? .online : .onDevice)
        state.send(.idle)
        level.send(0)
    }

    /// Forwards one assistant's streams while it is the active one.
    private func follow(_ from: Source, _ assistant: any VoiceAssistant) {
        let states = assistant.states(), levels = assistant.audioLevels(), transcript = assistant.transcript()
        subscriptions += [
            Task { [weak self] in
                for await value in states where self?.source == from { self?.state.send(value) }
            },
            Task { [weak self] in
                for await value in levels where self?.source == from { self?.level.send(value) }
            },
            Task { [weak self] in
                for await line in transcript where self?.source == from {
                    self?.forward(line, key: "\(from.rawValue).\(line.id)")
                }
            },
        ]
    }

    private func forward(_ line: TranscriptLine, key: String) {
        var line = line
        line.id = lineID(key)
        lines.send(line)
    }

    private func say(_ text: String) {
        lines.send(TranscriptLine(id: lineID(UUID().uuidString), speaker: .assistant, text: text))
    }

    private func lineID(_ key: String) -> Int {
        if let id = lineIDs[key] { return id }
        let id = lineIDs.count + 1
        lineIDs[key] = id
        return id
    }
}
