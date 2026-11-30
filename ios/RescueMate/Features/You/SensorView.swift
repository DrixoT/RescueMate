import RescueMateCore
import SwiftUI

/// The paired heart-rate sensor: its state and live value, finding and pairing one, and forgetting it.
struct SensorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Search: Equatable { case idle, searching, finished }
    @State private var search: Search = .idle
    @State private var found: [HeartRateSensor] = []
    @State private var connectingID: String?
    @State private var error: String?
    @State private var isConfirmingForget = false
    @State private var trace: [Double] = []

    /// How long to look before saying nothing was found.
    private let searchWindow: Duration = .seconds(20)
    private let traceLength = 40

    private var isBluetoothDenied: Bool { model.permissions[.bluetooth] == .denied }

    var body: some View {
        ScreenScaffold(title: "Heart-rate sensor", headerAccessory: { statusPill }) {
            VStack(alignment: .leading, spacing: Spacing.xxl) {
                Text("A Bluetooth chest strap or armband lets RescueMate notice a heart rate that's unusually high or low.")
                    .textStyle(.callout)
                    .foregroundStyle(Color.rm.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                content
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .textStyle(.footnote)
                        .foregroundStyle(Color.rm.amber)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.opacity)
                }
            }
            .animation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion), value: model.sensor)
            .animation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion), value: search)
            .animation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion), value: found)
        }
        .task(id: search) { await runSearch() }
        .onChange(of: model.emergency.heartRate) { _, sample in
            guard let sample else { return }
            trace = Array((trace + [Double(sample.bpm)]).suffix(traceLength))
        }
        .confirmationDialog("Forget this sensor?", isPresented: $isConfirmingForget, titleVisibility: .visible) {
            Button("Forget sensor", role: .destructive) { Task { await model.env.heartRate.forget() } }
        } message: {
            Text("RescueMate stops watching your heart rate until you pair a sensor again.")
        }
        .eclipse(.ambient)
    }

    @ViewBuilder private var statusPill: some View {
        switch model.sensor {
        case .connected: StatusPill("Connected", tone: .neutral, systemImage: "heart.fill", isLive: true)
        case .connecting: StatusPill("Connecting", tone: .neutral, systemImage: "antenna.radiowaves.left.and.right")
        case .lost: StatusPill("Disconnected", tone: .amber, systemImage: "heart.slash")
        case .none: EmptyView()
        }
    }

    @ViewBuilder private var content: some View {
        switch model.sensor {
        case .connected(let sensor):
            VitalTile(label: sensor.name, systemImage: "heart.fill",
                      value: model.emergency.heartRate.map { "\($0.bpm)" }, unit: "bpm",
                      caption: "Live from your sensor", emptyCaption: "Waiting for the first reading",
                      traceSamples: trace)
            forgetButton
        case .connecting(let sensor):
            GlassCard {
                HStack(spacing: Spacing.m) {
                    ProgressView().tint(Color.rm.textSecondary)
                    Text("Connecting to \(sensor.name). Keep it on and close to your iPhone.")
                        .textStyle(.callout)
                        .foregroundStyle(Color.rm.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        case .lost(let sensor):
            GlassCard(edgeTint: Color.rm.amber) {
                Label {
                    Text("Heart rate isn't being watched. RescueMate reconnects to \(sensor.name) when it's back in range.")
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "heart.slash").foregroundStyle(Color.rm.amber)
                }
                .textStyle(.callout)
                .foregroundStyle(Color.rm.textPrimary)
            }
            forgetButton
        case .none:
            if isBluetoothDenied {
                ReadinessRow(title: "Bluetooth is off for RescueMate",
                             detail: "Allow Bluetooth in Settings so RescueMate can find your sensor.",
                             actionLabel: "Turn on", systemImage: "antenna.radiowaves.left.and.right.slash") {
                    openSettings()
                }
            } else {
                finder
            }
        }
    }

    @ViewBuilder private var finder: some View {
        switch search {
        case .idle:
            PrimaryButton("Find a sensor", systemImage: "dot.radiowaves.left.and.right") { start() }
        case .searching, .finished:
            VStack(alignment: .leading, spacing: Spacing.m) {
                HStack(spacing: Spacing.s) {
                    if search == .searching { ProgressView().tint(Color.rm.textTertiary).controlSize(.small) }
                    TelemetryLabel(search == .searching ? "Searching nearby" : "Search finished")
                }
                // The sensors found are rows of one glass group.
                if !found.isEmpty {
                    GlassCard(padding: 0) {
                        VStack(spacing: 0) {
                            ForEach(Array(found.enumerated()), id: \.element.id) { index, sensor in
                                if index > 0 { Hairline() }
                                sensorRow(sensor).staggerReveal(index: index)
                            }
                        }
                    }
                }
                if search == .finished && found.isEmpty {
                    EmptyState(message: "No sensors found. Check that yours is on and worn, then search again.",
                               actionTitle: "Search again", actionSystemImage: "arrow.clockwise") { start() }
                } else if search == .finished {
                    QuietButton("Search again", systemImage: "arrow.clockwise") { start() }
                }
            }
        }
    }

    private func sensorRow(_ sensor: HeartRateSensor) -> some View {
        Button {
            Task { await connect(sensor) }
        } label: {
            HStack(spacing: Spacing.m) {
                Image(systemName: "heart")
                    .font(.body.weight(.medium))
                    .foregroundStyle(Color.rm.textSecondary)
                    .frame(width: Metrics.iconLarge)
                Text(sensor.name)
                    .textStyle(.headline)
                    .foregroundStyle(Color.rm.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Spacing.s)
                if connectingID == sensor.id {
                    ProgressView().tint(Color.rm.textSecondary)
                } else {
                    TelemetryLabel("Connect", color: Color.rm.textSecondary)
                }
            }
            .padding(.horizontal, Spacing.xl)
            .padding(.vertical, Spacing.l)
            .frame(maxWidth: .infinity, minHeight: Metrics.buttonHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableCardStyle())
        .disabled(connectingID != nil)
        .accessibilityLabel(sensor.name)
        .accessibilityValue(connectingID == sensor.id ? "Connecting" : "")
        .accessibilityHint("Double-tap to connect.")
    }

    private var forgetButton: some View {
        SecondaryButton("Forget this sensor", systemImage: "minus.circle") { isConfirmingForget = true }
    }

    // MARK: - Actions

    private func start() {
        error = nil
        found = []
        search = .searching
    }

    private func runSearch() async {
        guard search == .searching else { return }
        let results = model.env.heartRate.scan()
        let reading = Task { for await sensors in results { found = sensors } }
        let timeout = Task {
            try? await Task.sleep(for: searchWindow)
            reading.cancel()
        }
        await withTaskCancellationHandler { await reading.value } onCancel: { reading.cancel() }
        timeout.cancel()
        if !Task.isCancelled { search = .finished }
    }

    private func connect(_ sensor: HeartRateSensor) async {
        error = nil
        connectingID = sensor.id
        defer { connectingID = nil }
        do {
            try await model.env.heartRate.connect(sensor)
            search = .idle
        } catch {
            self.error = error.localizedDescription
            Haptics.shared.error()
        }
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
    }
}

#Preview("Connected") {
    NavigationStack { SensorView() }.previewApp(.you)
}

#Preview("No sensor") {
    NavigationStack { SensorView() }.previewApp(.guardAttention)
}
