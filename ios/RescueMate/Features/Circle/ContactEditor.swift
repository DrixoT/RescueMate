import RescueMateCore
import SwiftUI

/// A contact being added or edited. `existingID` is set when editing.
struct ContactDraft: Identifiable {
    let id = UUID()
    var existingID: String?
    var name = ""
    var phone = ""
    var relationship = ""
    /// Numbers to choose from when the address book had more than one.
    var phoneChoices: [String] = []

    static func editing(_ contact: EmergencyContact) -> ContactDraft {
        ContactDraft(existingID: contact.id, name: contact.name, phone: contact.phone,
                     relationship: contact.relationship)
    }
}

/// Name, mobile number with country code, and relationship, validated before anything is saved.
struct ContactEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State var draft: ContactDraft
    /// Removes the contact with a chance to undo; only offered when editing.
    var onRemove: ((EmergencyContact) -> Void)?
    @State private var nameError: String?
    @State private var phoneError: String?
    @State private var relationshipError: String?

    private static let relationships = ["Partner", "Parent", "Sibling", "Child", "Friend", "Neighbor", "Doctor"]

    private var isEditing: Bool { draft.existingID != nil }

    var body: some View {
        NavigationStack {
            ScreenScaffold(title: isEditing ? "Edit contact" : "Add a contact") {
                VStack(alignment: .leading, spacing: Spacing.xl) {
                    Field(label: "Name", text: $draft.name, placeholder: "Their full name", error: nameError,
                          systemImage: "person", textContentType: .name, submitLabel: .next)
                    VStack(alignment: .leading, spacing: Spacing.m) {
                        Field(label: "Mobile number", text: $draft.phone, placeholder: "+44 7700 900123",
                              helperText: "Include the country code, starting with +.", error: phoneError,
                              systemImage: "phone", keyboardType: .phonePad, textContentType: .telephoneNumber)
                        if draft.phoneChoices.count > 1 {
                            choices(draft.phoneChoices, selected: draft.phone) { draft.phone = $0 }
                                .accessibilityLabel("Their numbers")
                        }
                    }
                    VStack(alignment: .leading, spacing: Spacing.m) {
                        Field(label: "How you know them", text: $draft.relationship, placeholder: "Sister, friend, neighbor",
                              error: relationshipError, systemImage: "heart", textContentType: nil)
                        choices(Self.relationships, selected: draft.relationship) { draft.relationship = $0 }
                    }
                    if isEditing, onRemove != nil {
                        QuietButton("Remove from your circle", systemImage: "person.badge.minus") { remove() }
                            .frame(maxWidth: .infinity)
                    }
                }
            } bottomBar: {
                PrimaryButton(isEditing ? "Save changes" : "Add to circle", action: save)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
            }
        }
        .presentationBackground(Color.rm.ink)
        .animation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion), value: nameError)
    }

    private func choices(_ options: [String], selected: String, pick: @escaping (String) -> Void) -> some View {
        RMFlowLayout {
            ForEach(options, id: \.self) { option in
                let isSelected = option == selected
                Button {
                    Haptics.shared.selection()
                    pick(option)
                } label: {
                    Text(option)
                        .textStyle(.footnote)
                        .foregroundStyle(isSelected ? Color.rm.textPrimary : Color.rm.textSecondary)
                        .padding(.horizontal, Spacing.l)
                        .frame(minHeight: Metrics.minHitTarget)
                        .background(Capsule().fill(isSelected ? Color.rm.pinkSoft : Color.rm.neutralSoft))
                        .overlay(Capsule().strokeBorder(isSelected ? Color.rm.pink : Color.rm.line,
                                                        lineWidth: Stroke.hairline))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    private func save() {
        nameError = nil
        phoneError = nil
        relationshipError = nil
        var name = "", phone = "", relationship = ""
        do { name = try Validation.name(draft.name) } catch { nameError = error.message }
        do { phone = try Validation.phone(draft.phone) } catch { phoneError = error.message }
        relationship = draft.relationship.trimmingCharacters(in: .whitespacesAndNewlines)
        if relationship.isEmpty { relationshipError = "Say how you know them." }
        if phoneError == nil,
           let twin = model.data.contacts.first(where: { $0.phone == phone && $0.id != draft.existingID }) {
            phoneError = "\(twin.name) already has this number in your circle."
        }
        guard nameError == nil, phoneError == nil, relationshipError == nil else {
            Haptics.shared.error()
            return
        }
        model.update { data in
            if let id = draft.existingID, let index = data.contacts.firstIndex(where: { $0.id == id }) {
                data.contacts[index].name = name
                data.contacts[index].phone = phone
                data.contacts[index].relationship = relationship
            } else if data.contacts.count < CircleLimit.max {
                data.contacts.append(EmergencyContact(id: UUID().uuidString, name: name, phone: phone,
                                                      relationship: relationship))
            }
        }
        dismiss()
    }

    private func remove() {
        guard let contact = model.data.contacts.first(where: { $0.id == draft.existingID }) else { return }
        dismiss()
        onRemove?(contact)
    }
}

/// The most people RescueMate will alert. Calls go in order, so a long list only delays help.
enum CircleLimit {
    static let max = 5
}

#Preview("Add") {
    Color.clear.sheet(isPresented: .constant(true)) {
        ContactEditor(draft: ContactDraft(name: "Riley Chen", phone: "+1 (415) 555-0104",
                                          phoneChoices: ["+1 (415) 555-0104", "+1 (415) 555-0199"]))
    }
    .previewApp(.circle)
}

#Preview("Edit") {
    Color.clear.sheet(isPresented: .constant(true)) {
        ContactEditor(draft: .editing(PreviewPersona.contacts[0]))
    }
    .previewApp(.circle)
}
