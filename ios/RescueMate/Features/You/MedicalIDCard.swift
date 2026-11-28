import RescueMateCore
import SwiftUI

/// What a responder needs at a glance: name, age, blood type, conditions, allergies, medications.
struct MedicalIDCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var medical: MedicalProfile { model.data.medical }
    private var name: String? { model.data.user.map(\.name).flatMap { $0.isEmpty ? nil : $0 } }
    private var birthDate: BirthDate? { model.data.user?.dateOfBirth ?? medical.dateOfBirth }

    var body: some View {
        GlassCard(padding: Spacing.xl) {
            VStack(alignment: .leading, spacing: Spacing.l) {
                // One line when it fits; on a narrow phone or at large text the sharing word drops below.
                ViewThatFits(in: .horizontal) {
                    HStack {
                        TelemetryLabel("Medical ID", color: Color.rm.pink, systemImage: "staroflife.fill")
                        Spacer(minLength: Spacing.s)
                        sharing
                    }
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        TelemetryLabel("Medical ID", color: Color.rm.pink, systemImage: "staroflife.fill")
                        sharing
                    }
                }

                // At accessibility sizes the blood type goes under the name, so neither squeezes the other.
                let isStacked = dynamicTypeSize.isAccessibilitySize
                let identity = isStacked
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: Spacing.l))
                    : AnyLayout(HStackLayout(alignment: .top, spacing: Spacing.l))
                identity {
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        Text(name ?? "Add your name")
                            .textStyle(.sectionTitle)
                            .foregroundStyle(Color.rm.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let birthDate {
                            Text(MedicalIDCard.ageLine(birthDate))
                                .textStyle(.callout)
                                .foregroundStyle(Color.rm.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if !isStacked { Spacer(minLength: 0) }
                    VStack(alignment: isStacked ? .leading : .trailing, spacing: Spacing.xs) {
                        TelemetryLabel("Blood")
                        Text(medical.bloodType?.rawValue ?? "—")
                            .textStyle(.heroNumber)
                            .foregroundStyle(medical.bloodType == nil ? Color.rm.textTertiary : Color.rm.textPrimary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Blood type")
                    .accessibilityValue(medical.bloodType?.rawValue ?? "Not added")
                }

                if chips.isEmpty {
                    Text("Add conditions, allergies and medications so responders know what matters.")
                        .textStyle(.footnote)
                        .foregroundStyle(Color.rm.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    RMFlowLayout {
                        ForEach(chips, id: \.self) { chip in
                            MedicalChip(text: chip.text, systemImage: chip.kind.systemImage)
                                .accessibilityLabel("\(chip.kind.name): \(chip.text)")
                        }
                    }
                }

                HStack(spacing: Spacing.xs) {
                    Spacer()
                    Text("Edit")
                        .textStyle(.headline)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .accessibilityHidden(true)
                }
                .foregroundStyle(Color.rm.textSecondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Double-tap to edit your medical details.")
    }

    @ViewBuilder private var sharing: some View {
        if model.data.settings.sharesMedicalDetails {
            TelemetryLabel("Shared in an emergency", systemImage: "person.2.fill")
        } else {
            TelemetryLabel("Not shared", systemImage: "lock.fill")
        }
    }

    private var chips: [Chip] {
        medical.conditions.map { Chip(kind: .condition, text: $0) }
            + medical.allergies.map { Chip(kind: .allergy, text: $0) }
            + medical.medications.map { Chip(kind: .medication, text: $0.name) }
    }

    private struct Chip: Hashable {
        var kind: MedicalKind
        var text: String
    }

    /// "Age 35 · Born 2 Sep 1991".
    static func ageLine(_ date: BirthDate, now: Date = .now) -> String {
        let calendar = Calendar.current
        guard let born = calendar.date(from: DateComponents(year: date.year, month: date.month, day: date.day)),
              let age = calendar.dateComponents([.year], from: born, to: now).year else { return "" }
        return "Age \(age) · Born \(born.formatted(.dateTime.day().month(.abbreviated).year()))"
    }
}

enum MedicalKind {
    case condition, allergy, medication

    var name: String {
        switch self {
        case .condition: "Condition"
        case .allergy: "Allergy"
        case .medication: "Medication"
        }
    }

    var systemImage: String {
        switch self {
        case .condition: "heart.text.square"
        case .allergy: "allergens"
        case .medication: "pills"
        }
    }
}

/// A read-only medical chip: icon plus text, so the kind is never told by color.
struct MedicalChip: View {
    let text: String
    let systemImage: String

    var body: some View {
        HStack(spacing: Spacing.xs) {
            Image(systemName: systemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.rm.textTertiary)
                .accessibilityHidden(true)
            Text(text)
                .textStyle(.footnote)
                .foregroundStyle(Color.rm.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s)
        .background(Capsule(style: .continuous).fill(Color.rm.neutralSoft))
        .overlay(Capsule(style: .continuous).strokeBorder(Color.rm.line, lineWidth: Stroke.hairline))
    }
}

#Preview {
    MedicalIDCard().padding(Spacing.gutter).previewApp(.you)
}
