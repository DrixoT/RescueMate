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
                // The header row: the eyebrow, and the way to edit, where the eye starts.
                HStack(spacing: Spacing.s) {
                    MedicalIDCard.eyebrow
                    Spacer(minLength: Spacing.s)
                    HStack(spacing: Spacing.xs) {
                        Text("Edit")
                            .textStyle(.headline)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(Color.rm.textSecondary)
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
                    BloodReading(value: medical.bloodType?.rawValue, alignment: isStacked ? .leading : .trailing)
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

                sharing
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Double-tap to edit your medical details.")
    }

    /// Who sees this card, said once, under what they would see.
    private var sharing: some View {
        let isShared = model.data.settings.sharesMedicalDetails
        return Label(
            isShared ? "Shared with your circle in an emergency" : "Not shared with your circle",
            systemImage: isShared ? "person.2.fill" : "lock.fill"
        )
        .textStyle(.footnote)
        .foregroundStyle(Color.rm.textTertiary)
        .fixedSize(horizontal: false, vertical: true)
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

    /// The card's pink eyebrow, also on the Medical ID an incoming alert shows.
    static var eyebrow: TelemetryLabel {
        TelemetryLabel("Medical ID", color: Color.rm.pink, systemImage: "staroflife.fill")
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

    var pluralName: String {
        switch self {
        case .condition: "Conditions"
        case .allergy: "Allergies"
        case .medication: "Medications"
        }
    }

    var systemImage: String {
        switch self {
        case .condition: "cross.case"
        case .allergy: "allergens"
        case .medication: "pills"
        }
    }
}

/// The blood type as the card's large reading, under a "Blood" eyebrow. One VoiceOver element that says it in
/// words ("Blood type, O positive"), since "O+" is read as "O plus".
struct BloodReading: View {
    let value: String?
    var alignment: HorizontalAlignment = .leading

    var body: some View {
        VStack(alignment: alignment, spacing: Spacing.xs) {
            TelemetryLabel("Blood")
            Text(value ?? "—")
                .textStyle(.heroNumber)
                .foregroundStyle(value == nil ? Color.rm.textTertiary : Color.rm.textPrimary)
                .lineLimit(1)
                .fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Blood type")
        .accessibilityValue(value.map(Self.spoken) ?? "Not added")
    }

    static func spoken(_ value: String) -> String {
        value.replacingOccurrences(of: "+", with: " positive").replacingOccurrences(of: "-", with: " negative")
    }
}

/// A read-only medical chip: icon plus text, so the kind is never told by color. Every kind's symbol is set
/// at the label's own size and sits on its baseline, so a row of chips shares one baseline.
struct MedicalChip: View {
    let text: String
    let systemImage: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.xs) {
            Image(systemName: systemImage)
                .font(.footnote.weight(.semibold))
                .imageScale(.small)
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
