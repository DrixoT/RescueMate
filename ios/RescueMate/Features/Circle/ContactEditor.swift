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
    var scannedCode: ContactCode?

    static func editing(_ contact: EmergencyContact) -> ContactDraft {
        ContactDraft(existingID: contact.id, name: contact.name, phone: contact.phone,
                     relationship: contact.relationship)
    }
}

/// Name, mobile number with country code, and relationship, validated before anything is saved.
///
/// Presentable from anywhere (Circle, Setup): it reads only the `circle` it is given and hands the validated
/// contact to `onSave`; the caller stores it. A new contact keeps its draft's id, so the caller can tell an add
/// (an id not in its list) from an edit. The five-person limit and duplicate numbers are checked against `circle`.
struct ContactEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State var draft: ContactDraft
    /// The caller's contacts, in call order.
    let circle: [EmergencyContact]
    /// Called once with the validated contact, just before the editor dismisses.
    let onSave: (EmergencyContact) -> Void
    /// Removes the contact with a chance to undo; only offered when editing.
    var onRemove: ((EmergencyContact) -> Void)?
    @State private var nameError: String?
    @State private var phoneError: String?
    @State private var relationshipError: String?

    private static let relationships = ["Partner", "Parent", "Sibling", "Child", "Friend", "Neighbor", "Doctor"]

    private var isEditing: Bool { draft.existingID != nil }
    private var isFull: Bool { !isEditing && circle.count >= CircleLimit.max }

    var body: some View {
        NavigationStack {
            ScreenScaffold(title: isEditing ? "Edit contact" : "Add a contact") {
                VStack(alignment: .leading, spacing: Spacing.xl) {
                    if isFull {
                        Label("Your circle is full. RescueMate calls up to five people; remove someone to add another.",
                              systemImage: "exclamationmark.triangle.fill")
                            .textStyle(.footnote)
                            .foregroundStyle(Color.rm.amber)
                            .fixedSize(horizontal: false, vertical: true)
                    }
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
                PrimaryButton(isEditing ? "Save changes" : "Add to circle", isDisabled: isFull, action: save)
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
                    withAnimation(Motion.resolved(Motion.press, reduceMotion: reduceMotion)) { pick(option) }
                } label: {
                    // Glass like every capsule; the pick is a brighter fill, a checkmark and white words, so the
                    // one pink on this sheet stays the save button.
                    HStack(spacing: Spacing.xs) {
                        if isSelected {
                            Image(systemName: "checkmark")
                                .font(.caption.weight(.bold))
                                .accessibilityHidden(true)
                        }
                        Text(option)
                            .textStyle(.footnote)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(isSelected ? Color.rm.textPrimary : Color.rm.textSecondary)
                    .padding(.horizontal, Spacing.l)
                    .padding(.vertical, Spacing.s)
                    .frame(minHeight: Metrics.minHitTarget)
                    .background {
                        if isSelected {
                            Capsule(style: .continuous).fill(Color.rm.lineStrong)
                        }
                    }
                    .glassCapsule(interactive: true)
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
           let twin = circle.first(where: { $0.id != draft.existingID && (try? Validation.phone($0.phone)) == phone }) {
            phoneError = "\(twin.name) already has this number in your circle."
        }
        guard !isFull, nameError == nil, phoneError == nil, relationshipError == nil else {
            Haptics.shared.error()
            return
        }
        var contact = circle.first(where: { $0.id == draft.existingID })
            ?? EmergencyContact(id: draft.id.uuidString, name: name, phone: phone, relationship: relationship)
        if let code = draft.scannedCode, code.phone == phone {
            contact.linkedUID = code.uid
        } else if (try? Validation.phone(contact.phone)) != phone {
            contact.linkedUID = nil
        }
        contact.name = name
        contact.phone = phone
        contact.relationship = relationship
        onSave(contact)
        dismiss()
    }

    private func remove() {
        guard let contact = circle.first(where: { $0.id == draft.existingID }) else { return }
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
                                          phoneChoices: ["+1 (415) 555-0104", "+1 (415) 555-0199"]),
                      circle: PreviewPersona.contacts, onSave: { _ in })
    }
    .previewApp(.circle)
}

#Preview("Edit") {
    Color.clear.sheet(isPresented: .constant(true)) {
        ContactEditor(draft: .editing(PreviewPersona.contacts[0]), circle: PreviewPersona.contacts, onSave: { _ in })
    }
    .previewApp(.circle)
}
