import RescueMateCore
import SwiftUI

/// Past emergencies, newest first: what started it, when, how it ended, who was reached.
struct HistoryView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScreenScaffold(title: "History") {
            VStack(alignment: .leading, spacing: Spacing.m) {
                if model.data.history.isEmpty {
                    EmptyState(message: "Past emergencies will appear here, with how each one ended and who was reached.")
                } else {
                    // One record per row of one glass group, newest first.
                    GlassCard(padding: 0) {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(model.data.history.enumerated()), id: \.element.id) { index, record in
                                if index > 0 { Hairline() }
                                HistoryRow(record: record, contacts: model.data.contacts)
                                    .staggerReveal(index: index)
                            }
                        }
                    }
                }
            }
        }
        .eclipse(.ambient)
    }
}

private struct HistoryRow: View {
    let record: EmergencyRecord
    let contacts: [EmergencyContact]

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            HStack(alignment: .top, spacing: Spacing.m) {
                Image(systemName: record.event.kind.historySymbol)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.rm.textSecondary)
                    .frame(width: Metrics.avatarSize, height: Metrics.avatarSize)
                    .background(Circle().fill(Color.rm.neutralSoft))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Text(record.event.kind.historyTitle)
                        .textStyle(.headline)
                        .foregroundStyle(Color.rm.textPrimary)
                    Text(record.event.triggeredAt.formatted(date: .abbreviated, time: .shortened))
                        .textStyle(.footnote)
                        .foregroundStyle(Color.rm.textSecondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }

            outcome

            if let reached {
                Text(reached)
                    .textStyle(.footnote)
                    .foregroundStyle(Color.rm.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Spacing.xl)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var outcome: some View {
        switch record.outcome {
        case .cancelled:
            InlineStatus("You were OK", tone: .neutral, systemImage: "checkmark.circle")
        case .markedSafe:
            InlineStatus("Marked safe", tone: .signal, systemImage: "checkmark.shield.fill")
        }
    }

    /// "Maya Rivera answered. Sam Okafor and Jordan Lee were texted." or the cancelled sentence.
    private var reached: String? {
        if record.outcome == .cancelled {
            return "You said you were OK after \(duration). Nobody was alerted."
        }
        func names(_ match: (ContactAttempt.Status) -> Bool) -> [String] {
            record.attempts.filter { match($0.status) }.map { attempt in
                contacts.first { $0.id == attempt.contactID }?.name ?? "Someone no longer in your circle"
            }
        }
        let answered = names { $0 == .reached }
        let texted = names { $0 == .texted }
        let failed = names { if case .failed = $0 { true } else { false } }
        var lines: [String] = []
        if !answered.isEmpty { lines.append("\(answered.formatted()) responded.") }
        if !texted.isEmpty { lines.append("\(texted.formatted()) \(texted.count == 1 ? "was" : "were") texted.") }
        if !failed.isEmpty { lines.append("\(failed.formatted()) couldn't be reached.") }
        if lines.isEmpty { lines.append("Nobody was reached before you marked yourself safe.") }
        lines.append("Lasted \(duration).")
        return lines.joined(separator: " ")
    }

    private var duration: String {
        let seconds = max(0, record.resolvedAt.timeIntervalSince(record.event.triggeredAt))
        return Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide,
                                                         maximumUnitCount: 2))
    }
}

private extension TriggerKind {
    var historyTitle: String {
        switch self {
        case .manualSOS: "You held SOS"
        case .fallDetected: "Possible fall"
        case .abnormalHeartRate: "Unusual heart rate"
        case .incoming: "Alert from your circle"
        }
    }

    var historySymbol: String {
        switch self {
        case .manualSOS: "hand.raised.fill"
        case .fallDetected: "figure.fall"
        case .abnormalHeartRate: "waveform.path.ecg"
        case .incoming: "bell.fill"
        }
    }
}

#Preview("Empty") {
    NavigationStack { HistoryView() }.previewApp(.you)
}

#Preview("Two emergencies") {
    HistoryPreview().previewApp(.you)
}

private struct HistoryPreview: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack { HistoryView() }
            .task {
                try? await Task.sleep(for: .milliseconds(300))
                let start = Date.now.addingTimeInterval(-86_400 * 3)
                let fall = EmergencyEvent(id: "fall", kind: .fallDetected, triggeredAt: start, location: nil)
                let sos = EmergencyEvent(id: "sos", kind: .manualSOS, triggeredAt: start.addingTimeInterval(-86_400 * 9),
                                         location: nil)
                let ids = PreviewPersona.contacts.map(\.id)
                model.update {
                    $0.history = [
                        EmergencyRecord(event: fall, outcome: .markedSafe, resolvedAt: start.addingTimeInterval(412),
                                        attempts: [ContactAttempt(contactID: ids[0], status: .reached, updatedAt: start),
                                                   ContactAttempt(contactID: ids[1], status: .texted, updatedAt: start),
                                                   ContactAttempt(contactID: ids[2], status: .texted, updatedAt: start)]),
                        EmergencyRecord(event: sos, outcome: .cancelled, resolvedAt: sos.triggeredAt.addingTimeInterval(14),
                                        attempts: []),
                    ]
                }
            }
    }
}
