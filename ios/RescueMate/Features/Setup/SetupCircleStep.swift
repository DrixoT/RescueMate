import RescueMateCore
import SwiftUI

/// Setup step 3: build the ordered emergency circle from Contacts or by hand.
/// Writes directly into `AppModel` so contacts are kept even offline and across restarts.
struct SetupCircleStep: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    @Binding var isShowingAddSheet: Bool

    @State private var draftContact: SetupContactDraft?
    @State private var isImportingContact = false
    @State private var importError: String?

    private var contacts: [EmergencyContact] {
        model.data.contacts
    }

    private var firstContactGivenName: String? {
        guard let first = contacts.first else { return nil }
        let given = first.name.split(whereSeparator: \.isWhitespace).first.map(String.init)
        return given ?? first.name
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xl) {
            VStack(alignment: .leading, spacing: Spacing.s) {
                Text("Your circle")
                    .textStyle(.screenTitle)
                    .foregroundStyle(Color.rm.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)

                if let firstName = firstContactGivenName {
                    Text("\(firstName) is called first, then everyone gets your location by text.")
                        .textStyle(.callout)
                        .foregroundStyle(Color.rm.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Add at least one person you trust. We'll call them in order if you need help.")
                        .textStyle(.callout)
                        .foregroundStyle(Color.rm.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let importError {
                importErrorBanner(importError)
            }

            if contacts.isEmpty {
                emptyCircleNotice
            } else {
                orderedContactsList
            }

            addButtons
        }
        .onChange(of: isShowingAddSheet) { _, shouldShow in
            guard shouldShow else { return }
            isShowingAddSheet = false
            draftContact = SetupContactDraft()
        }
        .sheet(item: $draftContact) { draft in
            AddContactSheet(
                draft: draft,
                existingPhones: Set(contacts.map(\.phone))
            ) { newContact in
                addContact(newContact)
            }
            .preferredColorScheme(.dark)
        }
    }

    // MARK: - Empty Notice

    private var emptyCircleNotice: some View {
        GlassCard(
            padding: Spacing.l,
            borderColor: contrast == .increased
                ? Color.rm.amber
                : Color.rm.amber.opacity(Metrics.wordmarkInnerGlowOpacity)
        ) {
            HStack(alignment: .top, spacing: Spacing.m) {
                Image(systemName: "person.crop.circle.badge.exclamationmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.rm.amber)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Text("Nobody can be alerted yet")
                        .textStyle(.headline)
                        .foregroundStyle(Color.rm.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("You can skip for now, but RescueMate can't call or text anyone until you add a contact.")
                        .textStyle(.footnote)
                        .foregroundStyle(Color.rm.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Ordered Contacts List

    private var orderedContactsList: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            TelemetryLabel("Call order", systemImage: "phone.fill")

            ForEach(Array(contacts.enumerated()), id: \.element.id) { index, contact in
                contactCard(contact, index: index)
                    .staggerReveal(index: index)
            }
        }
    }

    private func contactCard(_ contact: EmergencyContact, index: Int) -> some View {
        let subtitle: String = {
            if contact.relationship.isEmpty {
                return contact.phone
            }
            // The number is checked in the editor; the row says who they are, as the Circle tab does.
            return contact.relationship
        }()

        return GlassCard(padding: Spacing.l) {
            HStack(spacing: Spacing.m) {
                Text("\(index + 1)")
                    .textStyle(.telemetryLarge)
                    .foregroundStyle(index == 0 ? Color.rm.textPrimary : Color.rm.textTertiary)
                    .contentTransition(.numericText())
                    .frame(minWidth: Spacing.xl, alignment: .center)
                    .accessibilityHidden(true)

                ContactRow(
                    name: contact.name,
                    relationship: subtitle,
                    isEmbedded: true
                )

                Menu {
                    if index > 0 {
                        Button {
                            moveContact(at: index, by: -1)
                        } label: {
                            Label("Move up", systemImage: "arrow.up")
                        }
                    }

                    if index < contacts.count - 1 {
                        Button {
                            moveContact(at: index, by: 1)
                        } label: {
                            Label("Move down", systemImage: "arrow.down")
                        }
                    }

                    Button(role: .destructive) {
                        removeContact(id: contact.id)
                    } label: {
                        Label("Remove", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.rm.textSecondary)
                        .frame(width: Metrics.minHitTarget, height: Metrics.minHitTarget)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Options for \(contact.name)")
                .accessibilityHint("Reorder or remove this contact")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Move up") {
            if index > 0 { moveContact(at: index, by: -1) }
        }
        .accessibilityAction(named: "Move down") {
            if index < contacts.count - 1 { moveContact(at: index, by: 1) }
        }
        .accessibilityAction(named: "Remove \(contact.name)") {
            removeContact(id: contact.id)
        }
    }

    // MARK: - Add Actions

    private var addButtons: some View {
        VStack(spacing: Spacing.m) {
            SecondaryButton(
                "Choose from Contacts",
                systemImage: "person.crop.circle.badge.plus",
                isLoading: isImportingContact
            ) {
                Task { await importFromContacts() }
            }

            SecondaryButton(
                "Add by hand",
                systemImage: "plus",
                isDisabled: isImportingContact
            ) {
                importError = nil
                draftContact = SetupContactDraft()
            }
        }
    }

    private func importErrorBanner(_ message: String) -> some View {
        GlassCard(
            padding: Spacing.m,
            borderColor: contrast == .increased
                ? Color.rm.amber
                : Color.rm.amber.opacity(Metrics.wordmarkInnerGlowOpacity)
        ) {
            HStack(alignment: .top, spacing: Spacing.m) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Color.rm.amber)
                    .accessibilityHidden(true)

                Text(message)
                    .textStyle(.footnote)
                    .foregroundStyle(Color.rm.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .transition(.opacity)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Model Mutations

    private func importFromContacts() async {
        guard !isImportingContact else { return }
        importError = nil
        isImportingContact = true
        defer { isImportingContact = false }

        do {
            guard let picked = try await model.env.contactsImporter.pick() else { return }
            if picked.phoneNumbers.isEmpty {
                Haptics.shared.error()
                withAnimation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion)) {
                    importError = "\(picked.name) doesn't have a phone number saved. Add them by hand."
                }
                return
            }
            draftContact = SetupContactDraft(
                name: picked.name,
                phone: picked.phoneNumbers.first ?? "",
                pickedNumbers: picked.phoneNumbers
            )
        } catch {
            if let unavailable = error as? ServiceUnavailable {
                Haptics.shared.error()
                withAnimation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion)) {
                    importError = unavailable.message
                }
            } else if !(error is CancellationError) {
                Haptics.shared.error()
                withAnimation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion)) {
                    importError = "Couldn't open your contacts. Add the person by hand instead."
                }
            }
        }
    }

    private func addContact(_ contact: EmergencyContact) {
        withAnimation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion)) {
            model.update { snapshot in
                var entry = contact
                entry.isPrimary = snapshot.contacts.isEmpty
                snapshot.contacts.append(entry)
            }
        }
        Haptics.shared.contactReached()
    }

    private func moveContact(at index: Int, by delta: Int) {
        let target = index + delta
        guard contacts.indices.contains(index), contacts.indices.contains(target) else { return }
        Haptics.shared.selection()
        withAnimation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion)) {
            model.update { snapshot in
                let moved = snapshot.contacts.remove(at: index)
                snapshot.contacts.insert(moved, at: target)
                for i in snapshot.contacts.indices {
                    snapshot.contacts[i].isPrimary = (i == 0)
                }
            }
        }
    }

    private func removeContact(id: String) {
        Haptics.shared.selection()
        withAnimation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion)) {
            model.update { snapshot in
                snapshot.contacts.removeAll { $0.id == id }
                for i in snapshot.contacts.indices {
                    snapshot.contacts[i].isPrimary = (i == 0)
                }
            }
        }
    }
}

// MARK: - Contact Draft & Manual Entry Sheet

private struct SetupContactDraft: Identifiable {
    let id = UUID()
    var name: String = ""
    var phone: String = ""
    var pickedNumbers: [String] = []
}

private struct CallingCodeOption: Identifiable, Hashable {
    let id: String
    let label: String
    let code: String?
    let regionCodes: Set<String>

    var displayPrefix: String {
        if let code { return "+\(code)" }
        return "Other"
    }

    static let all: [CallingCodeOption] = [
        CallingCodeOption(id: "us", label: "US / Canada (+1)", code: "1", regionCodes: ["US", "CA"]),
        CallingCodeOption(id: "gb", label: "United Kingdom (+44)", code: "44", regionCodes: ["GB"]),
        CallingCodeOption(id: "au", label: "Australia (+61)", code: "61", regionCodes: ["AU"]),
        CallingCodeOption(id: "in", label: "India (+91)", code: "91", regionCodes: ["IN"]),
        CallingCodeOption(id: "de", label: "Germany (+49)", code: "49", regionCodes: ["DE"]),
        CallingCodeOption(id: "fr", label: "France (+33)", code: "33", regionCodes: ["FR"]),
        CallingCodeOption(id: "it", label: "Italy (+39)", code: "39", regionCodes: ["IT"]),
        CallingCodeOption(id: "es", label: "Spain (+34)", code: "34", regionCodes: ["ES"]),
        CallingCodeOption(id: "jp", label: "Japan (+81)", code: "81", regionCodes: ["JP"]),
        CallingCodeOption(id: "br", label: "Brazil (+55)", code: "55", regionCodes: ["BR"]),
        CallingCodeOption(id: "mx", label: "Mexico (+52)", code: "52", regionCodes: ["MX"]),
        CallingCodeOption(id: "sg", label: "Singapore (+65)", code: "65", regionCodes: ["SG"]),
        CallingCodeOption(id: "other", label: "Other (type + code)", code: nil, regionCodes: []),
    ]

    static var localeDefault: CallingCodeOption {
        let region = Locale.current.region?.identifier.uppercased() ?? "US"
        return all.first { $0.regionCodes.contains(region) } ?? all[0]
    }
}

private struct AddContactSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    let draft: SetupContactDraft
    let existingPhones: Set<String>
    let onSave: (EmergencyContact) -> Void

    @State private var name: String
    @State private var phone: String
    @State private var selectedCallingCode: CallingCodeOption
    @State private var selectedRelationship: String = "Partner"
    @State private var customRelationship = ""

    @State private var nameError: String?
    @State private var phoneError: String?

    private static let relationshipPresets = [
        "Partner",
        "Sister",
        "Brother",
        "Parent",
        "Child",
        "Friend",
        "Neighbor",
        "Doctor",
        "Other",
    ]

    init(
        draft: SetupContactDraft,
        existingPhones: Set<String>,
        onSave: @escaping (EmergencyContact) -> Void
    ) {
        self.draft = draft
        self.existingPhones = existingPhones
        self.onSave = onSave
        _name = State(initialValue: draft.name)
        _phone = State(initialValue: draft.phone)
        _selectedCallingCode = State(initialValue: .localeDefault)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.xl) {
                    Field(
                        label: "Full name",
                        text: $name,
                        placeholder: "Maya Rivera",
                        error: nameError,
                        systemImage: "person",
                        textContentType: .name,
                        submitLabel: .next
                    )
                    .onChange(of: name) { _, _ in
                        if nameError != nil { nameError = nil }
                    }

                    if draft.pickedNumbers.count > 1 {
                        pickedNumbersSection
                    }

                    phoneSection
                    relationshipSection
                }
                .padding(.horizontal, Spacing.gutter)
                .padding(.vertical, Spacing.l)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.rm.void)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: Spacing.s) {
                    PrimaryButton("Add to circle") {
                        saveContact()
                    }
                }
                .padding(.horizontal, Spacing.gutter)
                .padding(.vertical, Spacing.l)
                .background(Color.rm.void)
            }
            .navigationTitle("Add a contact")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .foregroundStyle(Color.rm.textSecondary)
                }
            }
        }
    }

    private var pickedNumbersSection: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text("Choose a number")
                .textStyle(.footnote)
                .foregroundStyle(Color.rm.textSecondary)

            RMFlowLayout(horizontalSpacing: Spacing.s, verticalSpacing: Spacing.s) {
                ForEach(draft.pickedNumbers, id: \.self) { number in
                    let isSelected = phone == number
                    Button {
                        Haptics.shared.selection()
                        phone = number
                        phoneError = nil
                    } label: {
                        HStack(spacing: Spacing.xs) {
                            if isSelected {
                                Image(systemName: "checkmark")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(Color.rm.pink)
                                    .accessibilityHidden(true)
                            }
                            Text(number)
                                .textStyle(.footnote)
                                .foregroundStyle(isSelected ? Color.rm.textPrimary : Color.rm.textSecondary)
                        }
                        .padding(.horizontal, Spacing.l)
                        .padding(.vertical, Spacing.s)
                        .frame(minHeight: Metrics.minHitTarget)
                        .background(Capsule(style: .continuous).fill(isSelected ? Color.rm.pinkSoft : Color.rm.neutralSoft))
                        .overlay {
                            Capsule(style: .continuous)
                                .strokeBorder(isSelected ? Color.rm.pink : Color.rm.line, lineWidth: Stroke.hairline)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var phoneSection: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack(spacing: Spacing.s) {
                Text("Country code")
                    .textStyle(.footnote)
                    .foregroundStyle(Color.rm.textSecondary)

                Spacer(minLength: Spacing.s)

                Menu {
                    ForEach(CallingCodeOption.all) { option in
                        Button {
                            Haptics.shared.selection()
                            selectedCallingCode = option
                            phoneError = nil
                        } label: {
                            if option == selectedCallingCode {
                                Label(option.label, systemImage: "checkmark")
                            } else {
                                Text(option.label)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: Spacing.xs) {
                        Text(selectedCallingCode.label)
                            .textStyle(.footnote)
                            .foregroundStyle(Color.rm.textPrimary)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.rm.textSecondary)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, Spacing.m)
                    .frame(minHeight: Metrics.minHitTarget)
                    .smokedGlass(cornerRadius: Radius.control, borderColor: Color.rm.lineStrong)
                }
                .accessibilityLabel("Country calling code: \(selectedCallingCode.label)")
            }

            Field(
                label: "Mobile number",
                text: $phone,
                placeholder: selectedCallingCode.code == nil ? "+44 7700 900123" : "(415) 555-0101",
                helperText: selectedCallingCode.code == nil
                    ? "Include + and the country code."
                    : "Numbers without + use \(selectedCallingCode.displayPrefix).",
                error: phoneError,
                systemImage: "phone",
                keyboardType: .phonePad,
                textContentType: .telephoneNumber,
                submitLabel: .done
            )
            .onChange(of: phone) { _, _ in
                if phoneError != nil { phoneError = nil }
            }
        }
    }

    private var relationshipSection: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            Text("Relationship")
                .textStyle(.footnote)
                .foregroundStyle(Color.rm.textSecondary)

            RMFlowLayout(horizontalSpacing: Spacing.s, verticalSpacing: Spacing.s) {
                ForEach(Self.relationshipPresets, id: \.self) { relation in
                    let isSelected = selectedRelationship == relation
                    let shape = Capsule(style: .continuous)

                    Button {
                        Haptics.shared.selection()
                        withAnimation(Motion.resolved(Motion.press, reduceMotion: reduceMotion)) {
                            selectedRelationship = relation
                        }
                    } label: {
                        HStack(spacing: Spacing.xs) {
                            if isSelected {
                                Image(systemName: "checkmark")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(Color.rm.pink)
                                    .accessibilityHidden(true)
                            }
                            Text(relation)
                                .textStyle(.footnote)
                                .foregroundStyle(isSelected ? Color.rm.textPrimary : Color.rm.textSecondary)
                        }
                        .padding(.horizontal, Spacing.l)
                        .padding(.vertical, Spacing.s)
                        .frame(minHeight: Metrics.minHitTarget)
                        .background {
                            if reduceTransparency {
                                shape.fill(Color.rm.ink)
                                    .overlay {
                                        if isSelected { shape.fill(Color.rm.pinkSoft) }
                                    }
                            } else {
                                ZStack {
                                    shape.fill(.thinMaterial)
                                    shape.fill(Color.rm.inkSurface)
                                    if isSelected { shape.fill(Color.rm.pinkSoft) }
                                }
                            }
                        }
                        .overlay {
                            shape.strokeBorder(
                                isSelected
                                    ? Color.rm.pink
                                    : (contrast == .increased ? Color.rm.lineHighContrast : Color.rm.line),
                                lineWidth: (isSelected || contrast == .increased) ? Stroke.focus : Stroke.hairline
                            )
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(relation)
                    .accessibilityValue(isSelected ? "Selected" : "Not selected")
                    .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
                }
            }

            if selectedRelationship == "Other" {
                Field(
                    label: "Describe relationship",
                    text: $customRelationship,
                    placeholder: "Caretaker, roommate, coach",
                    submitLabel: .done
                )
            }
        }
    }

    private func saveContact() {
        var validName: String?
        do {
            validName = try Validation.name(name)
            nameError = nil
        } catch {
            nameError = error.message
        }

        var validPhone: String?
        do {
            let normalized = try Validation.phone(phone, defaultCallingCode: selectedCallingCode.code)
            if existingPhones.contains(normalized) {
                phoneError = "That phone number is already in your circle."
            } else {
                validPhone = normalized
                phoneError = nil
            }
        } catch {
            phoneError = error.message
        }

        guard let validName, let validPhone else {
            Haptics.shared.error()
            return
        }

        let relationship: String = {
            if selectedRelationship == "Other" {
                let trimmed = customRelationship.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? "Contact" : trimmed
            }
            return selectedRelationship
        }()

        let contact = EmergencyContact(
            id: UUID().uuidString,
            name: validName,
            phone: validPhone,
            relationship: relationship
        )
        onSave(contact)
        dismiss()
    }
}
