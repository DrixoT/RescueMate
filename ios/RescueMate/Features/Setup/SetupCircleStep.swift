import RescueMateCore
import SwiftUI

/// Setup step 3: build the ordered emergency circle from Contacts or by hand.
/// Writes directly into `AppModel` so contacts are kept even offline and across restarts.
struct SetupCircleStep: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    @Binding var isShowingAddSheet: Bool

    @State private var draftContact: ContactDraft?
    @State private var isImportingContact = false
    @State private var importError: String?

    private var contacts: [EmergencyContact] {
        model.data.contacts
    }

    private var isFull: Bool { contacts.count >= CircleLimit.max }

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
            draftContact = ContactDraft()
        }
        .sheet(item: $draftContact) { draft in
            ContactEditor(draft: draft, circle: contacts) { contact in
                model.update { data in
                    if let index = data.contacts.firstIndex(where: { $0.id == contact.id }) {
                        data.contacts[index] = contact
                    } else if data.contacts.count < CircleLimit.max {
                        data.contacts.append(contact)
                    }
                }
            }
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
            TelemetryLabel("Call order")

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

    @ViewBuilder private var addButtons: some View {
        if isFull {
            Label("Your circle is full. RescueMate calls up to five people; remove someone to add another.",
                  systemImage: "person.2.badge.minus")
                .textStyle(.footnote)
                .foregroundStyle(Color.rm.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            addButtonStack
        }
    }

    private var addButtonStack: some View {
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
                draftContact = ContactDraft()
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
            // Same normalisation as the Circle tab, so the editor's number choices match what it saves.
            let numbers = picked.phoneNumbers.map { (try? Validation.phone($0)) ?? $0 }
            draftContact = ContactDraft(name: picked.name, phone: numbers.first ?? "", phoneChoices: numbers)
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
