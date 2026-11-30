import RescueMateCore
import SwiftUI

/// Edits everything on the Medical ID, and whether it goes to the circle during an emergency.
struct MedicalDetailsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var name = ""
    @State private var birthDate: Date?
    @State private var bloodType: BloodType?
    @State private var conditions: [String] = []
    @State private var allergies: [String] = []
    @State private var medications: [String] = []
    @State private var notes = ""
    @State private var shares = true
    @State private var editingKind: MedicalKind?
    @State private var nameError: String?
    @State private var birthDateError: String?
    @State private var isLoaded = false

    var body: some View {
        ScreenScaffold(title: "Medical details", eyebrow: "Medical ID") {
            VStack(alignment: .leading, spacing: Spacing.xxl) {
                Text("Responders and your circle see these only during an emergency, and only if you share them.")
                    .textStyle(.callout)
                    .foregroundStyle(Color.rm.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                Field(label: "Name", text: $name, placeholder: "Your full name", error: nameError,
                      systemImage: "person", textContentType: .name)
                birthDateRow
                bloodTypePicker
                // Conditions, allergies and medications belong together: one glass group, hairlines between.
                GlassCard(padding: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        tagRow(.condition, title: "Conditions", items: conditions)
                        Hairline()
                        tagRow(.allergy, title: "Allergies", items: allergies)
                        Hairline()
                        tagRow(.medication, title: "Medications", items: medications)
                    }
                }
                Field(label: "Notes for responders", text: $notes, placeholder: "Where your inhaler is, for example",
                      systemImage: "text.alignleft")
                shareToggle
            }
        } bottomBar: {
            PrimaryButton("Save", action: save)
        }
        .animation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion), value: birthDate == nil)
        .sheet(item: $editingKind) { kind in
            TagSheet(kind: kind, selection: binding(for: kind))
        }
        .onAppear(perform: load)
        .eclipse(.ambient)
    }

    // MARK: - Sections

    private var birthDateRow: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text("Date of birth")
                .textStyle(.footnote)
                .foregroundStyle(birthDateError == nil ? Color.rm.textSecondary : Color.rm.amber)
            HStack(spacing: Spacing.m) {
                if let date = birthDate {
                    DatePicker("Date of birth", selection: Binding(get: { date }, set: { birthDate = $0 }),
                               in: ...Date.now, displayedComponents: .date)
                        .labelsHidden()
                        .tint(Color.rm.pink)
                    Spacer(minLength: 0)
                    QuietButton("Remove") { birthDate = nil }
                } else {
                    SecondaryButton("Add date of birth", systemImage: "calendar") {
                        // A starting point for the wheel, shown and editable before anything is saved.
                        birthDate = Calendar.current.date(byAdding: .year, value: -30, to: .now)
                    }
                }
            }
            if let birthDateError {
                Label(birthDateError, systemImage: "exclamationmark.triangle.fill")
                    .textStyle(.footnote)
                    .foregroundStyle(Color.rm.amber)
            }
        }
    }

    private var bloodTypePicker: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text("Blood type")
                .textStyle(.footnote)
                .foregroundStyle(Color.rm.textSecondary)
            RMFlowLayout {
                ForEach(MedicalOptions.bloodTypes, id: \.self) { type in
                    choice(type.rawValue, isSelected: bloodType == type) { bloodType = type }
                }
                choice("Don't know", isSelected: bloodType == nil) { bloodType = nil }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Blood type")
    }

    private func choice(_ title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.shared.selection()
            withAnimation(Motion.resolved(Motion.press, reduceMotion: reduceMotion)) { action() }
        } label: {
            Text(title)
                .textStyle(.headline)
                .foregroundStyle(isSelected ? Color.rm.textPrimary : Color.rm.textSecondary)
                .padding(.horizontal, Spacing.l)
                .frame(minWidth: Metrics.buttonHeight, minHeight: Metrics.minHitTarget)
                .background(Capsule().fill(isSelected ? Color.rm.pinkSoft : Color.rm.neutralSoft))
                .overlay(Capsule().strokeBorder(isSelected ? Color.rm.pink : Color.rm.line,
                                                lineWidth: isSelected ? Stroke.focus : Stroke.hairline))
                .contentShape(Capsule())
        }
        .buttonStyle(PressableCardStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func tagRow(_ kind: MedicalKind, title: String, items: [String]) -> some View {
        Button {
            editingKind = kind
        } label: {
            VStack(alignment: .leading, spacing: Spacing.m) {
                HStack {
                    Label(title, systemImage: kind.systemImage)
                        .textStyle(.headline)
                        .foregroundStyle(Color.rm.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: Spacing.s)
                    Text(items.isEmpty ? "Add" : "Change")
                        .textStyle(.headline)
                        .foregroundStyle(Color.rm.textSecondary)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.rm.textTertiary)
                        .accessibilityHidden(true)
                }
                if items.isEmpty {
                    Text("None added")
                        .textStyle(.footnote)
                        .foregroundStyle(Color.rm.textTertiary)
                } else {
                    RMFlowLayout {
                        ForEach(items, id: \.self) { MedicalChip(text: $0, systemImage: kind.systemImage) }
                    }
                }
            }
            .padding(.horizontal, Spacing.xl)
            .padding(.vertical, Spacing.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableCardStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(items.isEmpty ? "None added" : items.joined(separator: ", "))
        .accessibilityHint("Double-tap to change.")
    }

    private var shareToggle: some View {
        GlassCard(padding: Spacing.xl) {
            Toggle(isOn: $shares) {
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Text("Share with my circle during an emergency")
                        .textStyle(.headline)
                        .foregroundStyle(Color.rm.textPrimary)
                    Text(shares
                         ? "Read out in the emergency call and shown in the app to the people alerted, so they can tell "
                             + "responders."
                         : "Your emergency alerts won't include these details.")
                        .textStyle(.footnote)
                        .foregroundStyle(Color.rm.textSecondary)
                        .contentTransition(.opacity)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .tint(Color.rm.pinkAction)
        }
    }

    private func binding(for kind: MedicalKind) -> Binding<[String]> {
        switch kind {
        case .condition: $conditions
        case .allergy: $allergies
        case .medication: $medications
        }
    }

    // MARK: - Load and save

    private func load() {
        guard !isLoaded else { return }
        isLoaded = true
        let data = model.data
        name = data.user?.name ?? ""
        let born = data.user?.dateOfBirth ?? data.medical.dateOfBirth
        birthDate = born.flatMap { Calendar.current.date(from: DateComponents(year: $0.year, month: $0.month, day: $0.day)) }
        bloodType = data.medical.bloodType
        conditions = data.medical.conditions
        allergies = data.medical.allergies
        medications = data.medical.medications.map(\.name)
        notes = data.medical.emergencyNotes ?? ""
        shares = data.settings.sharesMedicalDetails
    }

    private func save() {
        nameError = nil
        birthDateError = nil
        var validName = ""
        do { validName = try Validation.name(name) } catch { nameError = error.message }
        var born: BirthDate?
        if let birthDate {
            let calendar = Calendar.current
            let parts = calendar.dateComponents([.year, .month, .day], from: birthDate)
            let today = calendar.dateComponents([.year, .month, .day], from: .now)
            do {
                born = try Validation.dateOfBirth(
                    BirthDate(day: parts.day ?? 1, month: parts.month ?? 1, year: parts.year ?? 0),
                    today: BirthDate(day: today.day ?? 1, month: today.month ?? 1, year: today.year ?? 0))
            } catch {
                birthDateError = error.message
            }
        }
        guard nameError == nil, birthDateError == nil else {
            Haptics.shared.error()
            return
        }
        let trimmedNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        model.update { data in
            if data.user == nil { data.user = UserProfile(name: validName) }
            data.user?.name = validName
            data.user?.dateOfBirth = born
            data.medical.dateOfBirth = born
            data.medical.bloodType = bloodType
            data.medical.conditions = conditions
            data.medical.allergies = allergies
            // Keep dosage and the rest for medications that stay.
            let existing = data.medical.medications
            data.medical.medications = medications.map { name in
                existing.first { $0.name == name } ?? Medication(name: name)
            }
            data.medical.emergencyNotes = trimmedNotes.isEmpty ? nil : trimmedNotes
            data.settings.sharesMedicalDetails = shares
        }
        dismiss()
    }
}

extension MedicalKind: Identifiable {
    var id: Self { self }
}

/// The full option list for one kind, searchable, with custom entries.
private struct TagSheet: View {
    @Environment(\.dismiss) private var dismiss
    let kind: MedicalKind
    @Binding var selection: [String]
    @State private var tags: [String] = []
    @State private var selected: Set<String> = []

    private var catalog: [String] {
        switch kind {
        case .condition: MedicalOptions.conditions
        case .allergy: MedicalOptions.allergies
        case .medication: MedicalOptions.medications
        }
    }

    private var title: String {
        switch kind {
        case .condition: "Conditions"
        case .allergy: "Allergies"
        case .medication: "Medications"
        }
    }

    var body: some View {
        NavigationStack {
            ScreenScaffold(title: title) {
                TagPicker(label: "Search or add your own", tags: $tags, selectedTags: $selected)
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") {
                        // Keep the existing order, then add new picks in list order.
                        selection = selection.filter(selected.contains)
                            + tags.filter { selected.contains($0) && !selection.contains($0) }
                        dismiss()
                    }
                }
            }
        }
        .presentationBackground(Color.rm.ink)
        .onAppear {
            // Custom entries the catalog doesn't know go first, so they're visible.
            tags = selection.filter { !catalog.contains($0) } + catalog
            selected = Set(selection)
        }
    }
}

#Preview {
    NavigationStack { MedicalDetailsView() }.previewApp(.you)
}
