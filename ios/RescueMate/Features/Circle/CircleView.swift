import RescueMateCore
import SwiftUI

/// The circle: the people RescueMate alerts, in call order. Drag to reorder, swipe to remove (with undo),
/// tap to edit; add from Contacts, by hand or by scanning their code.
struct CircleView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var editing: ContactDraft?
    @State private var isShowingCode = false
    @State private var isScanning = false
    @State private var isChoosingSource = false
    @State private var isImporting = false
    @State private var importError: String?
    @State private var removed: Removed?
    @State private var afterScan: ContactDraft?

    private struct Removed: Equatable {
        var contact: EmergencyContact
        var index: Int
    }

    /// How long "Undo" stays after a removal.
    private let undoWindow: Duration = .seconds(5)

    private var contacts: [EmergencyContact] { model.data.contacts }
    private var isFull: Bool { contacts.count >= CircleLimit.max }

    var body: some View {
        List {
            header
                .staggerReveal(index: 0)
                .listRowInsets(rowInsets(top: Spacing.l, bottom: Spacing.xl))
                .plainRow()

            if contacts.isEmpty {
                EmptyState(message: "Add the people you trust. If you need help, RescueMate calls them in order.",
                           actionTitle: "Add a contact", actionSystemImage: "person.badge.plus",
                           isLoading: isImporting) { isChoosingSource = true }
                    .staggerReveal(index: 1)
                    .listRowInsets(rowInsets())
                    .plainRow()
            } else {
                ForEach(Array(contacts.enumerated()), id: \.element.id) { index, contact in
                    row(contact, at: index)
                        .staggerReveal(index: index + 1)
                        .listRowInsets(rowInsets())
                        .plainRow()
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button("Remove", systemImage: "trash", role: .destructive) { remove(contact) }
                                .tint(Color.rm.pink)
                        }
                }
                .onMove(perform: move)

                footer
                    .staggerReveal(index: contacts.count + 1)
                    .listRowInsets(rowInsets(top: Spacing.m))
                    .plainRow()
            }

            if let importError {
                Label(importError, systemImage: "exclamationmark.triangle.fill")
                    .textStyle(.footnote)
                    .foregroundStyle(Color.rm.amber)
                    .listRowInsets(rowInsets())
                    .plainRow()
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .contentMargins(.top, 0, for: .scrollContent)
        .contentMargins(.bottom, Spacing.hero, for: .scrollContent)
        .animation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion), value: contacts.map(\.id))
        .overlay(alignment: .bottom) { undoBar }
        // Tab roots carry no navigation bar, so the title sits at the same height on Circle, Assist and You.
        .toolbar(.hidden, for: .navigationBar)
        .confirmationDialog("Add a contact", isPresented: $isChoosingSource, titleVisibility: .visible) {
            addOptions
        }
        .sheet(item: $editing) { draft in
            ContactEditor(draft: draft, circle: contacts, onSave: save, onRemove: remove)
        }
        .sheet(isPresented: $isShowingCode) { MyCodeSheet() }
        .sheet(isPresented: $isScanning, onDismiss: {
            // One sheet at a time: the editor opens once the scanner has gone.
            editing = afterScan
            afterScan = nil
        }) {
            CodeScannerSheet(onScan: prepareScannedContact, onEnterByHand: { afterScan = ContactDraft() })
        }
        .task(id: removed) {
            guard removed != nil else { return }
            try? await Task.sleep(for: undoWindow)
            withAnimation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion)) { removed = nil }
        }
        .eclipse(.ambient)
    }

    // MARK: - Pieces

    private var header: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            // Baseline-aligned, so the title's top stays where `ScreenScaffold` puts every other tab's title.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.m) {
                    title
                    Spacer(minLength: Spacing.s)
                    myCodeButton
                }
                VStack(alignment: .leading, spacing: Spacing.s) {
                    title
                    myCodeButton
                }
            }
            Text(contacts.count > 1
                 ? "We call in this order, then text everyone your location. Hold and drag to change it."
                 : "If you need help, we call your circle in order and text everyone your location.")
                .textStyle(.callout)
                .foregroundStyle(Color.rm.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var title: some View {
        Text("Your circle")
            .textStyle(.screenTitle)
            .foregroundStyle(Color.rm.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    /// Shows the person's own QR code, for someone else to scan into their circle.
    private var myCodeButton: some View {
        Button { isShowingCode = true } label: {
            // An explicit row at a fixed height: a `Label` here collapsed to its icon and stretched
            // to the height of the header beside the baseline-aligned title.
            HStack(spacing: Spacing.s) {
                Image(systemName: "qrcode")
                    .font(.callout.weight(.semibold))
                    .accessibilityHidden(true)
                Text("Share my code")
                    .textStyle(.headline)
            }
            .foregroundStyle(Color.rm.textPrimary)
            .fixedSize()
            .padding(.horizontal, Spacing.l)
            .frame(height: Metrics.minHitTarget)
            .liquidGlassChrome(cornerRadius: Radius.chip, interactive: true)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows your code so someone can add you to their circle.")
    }

    private func row(_ contact: EmergencyContact, at index: Int) -> some View {
        CircleContactRow(
            contact: contact,
            index: index,
            onEdit: { editing = .editing(contact) },
            onMove: { moveBy(contact, $0) },
            onRemove: { remove(contact) }
        )
    }

    @ViewBuilder private var footer: some View {
        if isFull {
            VStack(alignment: .leading, spacing: Spacing.s) {
                Label("Your circle is full. RescueMate calls up to five people; remove someone to add another.",
                      systemImage: "person.2.badge.minus")
                    .textStyle(.footnote)
                    .foregroundStyle(Color.rm.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                QuietButton("Scan their code", systemImage: "qrcode.viewfinder") { isScanning = true }
            }
        } else {
            Menu {
                addOptions
            } label: {
                GlassCard(padding: 0) {
                    HStack(spacing: Spacing.m) {
                        if isImporting {
                            ProgressView().tint(Color.rm.textSecondary)
                                .frame(width: Metrics.avatarSize, height: Metrics.avatarSize)
                        } else {
                            Image(systemName: "plus")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(Color.rm.pink)
                                .frame(width: Metrics.avatarSize, height: Metrics.avatarSize)
                                .background(Circle().fill(Color.rm.pinkSoft))
                        }
                        VStack(alignment: .leading, spacing: Spacing.xs) {
                            Text("Add a contact")
                                .textStyle(.headline)
                                .foregroundStyle(Color.rm.textPrimary)
                            Text("\(CircleLimit.max - contacts.count) of \(CircleLimit.max) places left")
                                .textStyle(.footnote)
                                .foregroundStyle(Color.rm.textSecondary)
                                .contentTransition(.numericText())
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, Spacing.l)
                    .padding(.vertical, Spacing.m)
                }
            }
            .buttonStyle(PressableCardStyle())
            .disabled(isImporting)
        }
    }

    @ViewBuilder private var addOptions: some View {
        Button("Choose from Contacts", systemImage: "person.crop.circle") { Task { await importContact() } }
        Button("Scan their code", systemImage: "qrcode.viewfinder") { isScanning = true }
        Button("Enter by hand", systemImage: "keyboard") { editing = ContactDraft() }
    }

    @ViewBuilder private var undoBar: some View {
        if let removed {
            HStack(spacing: Spacing.m) {
                Text("\(removed.contact.name) removed")
                    .textStyle(.callout)
                    .foregroundStyle(Color.rm.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                QuietButton("Undo", systemImage: "arrow.uturn.backward") { undo() }
            }
            .padding(.leading, Spacing.l)
            .padding(.trailing, Spacing.xs)
            .padding(.vertical, Spacing.xs)
            .liquidGlassChrome(cornerRadius: Radius.card, interactive: true)
            .padding(.horizontal, Spacing.gutter)
            .padding(.bottom, Spacing.s)
            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            .accessibilityElement(children: .contain)
        }
    }

    private func rowInsets(top: CGFloat = Spacing.xs, bottom: CGFloat = Spacing.xs) -> EdgeInsets {
        EdgeInsets(top: top, leading: Spacing.gutter, bottom: bottom, trailing: Spacing.gutter)
    }

    // MARK: - Changes

    private func prepareScannedContact(_ code: ContactCode) {
        var draft = ContactDraft(name: code.name, phone: code.phone)
        if code.uid != nil {
            if let existing = contacts.first(where: { (try? Validation.phone($0.phone)) == code.phone }) {
                draft = .editing(existing)
            }
            draft.scannedCode = code
        }
        afterScan = draft
    }

    private func move(from source: IndexSet, to destination: Int) {
        Haptics.shared.selection()
        model.update { $0.contacts.move(fromOffsets: source, toOffset: destination) }
    }

    private func moveBy(_ contact: EmergencyContact, _ step: Int) {
        guard let index = contacts.firstIndex(of: contact), contacts.indices.contains(index + step) else { return }
        move(from: [index], to: step > 0 ? index + step + 1 : index + step)
        UIAccessibility.post(notification: .announcement, argument: "\(contact.name) is now number \(index + step + 1)")
    }

    /// Adds a new contact at the end of the call order, or updates the one being edited.
    private func save(_ contact: EmergencyContact) {
        model.update { data in
            if let index = data.contacts.firstIndex(where: { $0.id == contact.id }) {
                data.contacts[index] = contact
            } else if data.contacts.count < CircleLimit.max {
                data.contacts.append(contact)
            }
        }
    }

    private func remove(_ contact: EmergencyContact) {
        guard let index = contacts.firstIndex(where: { $0.id == contact.id }) else { return }
        Haptics.shared.selection()
        withAnimation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion)) {
            removed = Removed(contact: contact, index: index)
            model.update { $0.contacts.remove(at: index) }
        }
        UIAccessibility.post(notification: .announcement, argument: "\(contact.name) removed. Undo is available.")
    }

    private func undo() {
        guard let removed, !isFull, !contacts.contains(where: { $0.id == removed.contact.id }) else { return }
        withAnimation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion)) {
            model.update { $0.contacts.insert(removed.contact, at: min(removed.index, $0.contacts.count)) }
            self.removed = nil
        }
    }

    private func importContact() async {
        importError = nil
        isImporting = true
        defer { isImporting = false }
        do {
            guard let picked = try await model.env.contactsImporter.pick() else { return }
            let numbers = picked.phoneNumbers.map { (try? Validation.phone($0)) ?? $0 }
            editing = ContactDraft(name: picked.name, phone: numbers.first ?? "", phoneChoices: numbers)
        } catch {
            importError = error.localizedDescription
            Haptics.shared.error()
        }
    }
}

/// Press feedback for whole-card buttons: scale 0.97 on the press spring.
/// One person in the call order, drawn the same on the Circle tab and in setup: position, who they are,
/// and the drag handle. Tap edits; VoiceOver can move them up or down, or remove them.
struct CircleContactRow: View {
    let contact: EmergencyContact
    let index: Int
    let onEdit: () -> Void
    /// -1 moves up one place, 1 moves down one.
    let onMove: (Int) -> Void
    let onRemove: () -> Void

    private var linkDetail: String? {
        guard let uid = contact.linkedUID, ArmPayload.Contact.acceptsUID(uid) else { return nil }
        return "Also alerted in the app."
    }

    var body: some View {
        Button(action: onEdit) {
            // ContactRow brings its own vertical padding when embedded.
            GlassCard(padding: 0) {
                HStack(spacing: Spacing.m) {
                    Text("\(index + 1)")
                        .textStyle(.telemetryLarge)
                        .foregroundStyle(index == 0 ? Color.rm.textPrimary : Color.rm.textTertiary)
                        .contentTransition(.numericText(value: Double(index)))
                        .frame(minWidth: Spacing.l)
                    // The whole width, so the linked line stays on one line beside the handle.
                    ContactRow(name: contact.name, relationship: contact.relationship, statusDetail: linkDetail,
                               isEmbedded: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "line.3.horizontal")
                        .font(.body.weight(.medium))
                        .foregroundStyle(Color.rm.textTertiary)
                }
                .padding(.horizontal, Spacing.l)
            }
            .contentShape(.dragPreview, RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        }
        .buttonStyle(PressableCardStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([contact.name, contact.relationship, linkDetail].compactMap { $0 }
            .filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityValue(index == 0 ? "Called first" : "Called number \(index + 1)")
        .accessibilityHint("Double-tap to edit.")
        .accessibilityAction(named: "Move up") { onMove(-1) }
        .accessibilityAction(named: "Move down") { onMove(1) }
        .accessibilityAction(named: "Remove") { onRemove() }
    }
}

struct PressableCardStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? Motion.pressScale : 1)
            .opacity(configuration.isPressed ? Metrics.pressedOpacity : 1)
            .animation(Motion.resolved(Motion.press, reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

extension View {
    /// A list row with no background or separator, so the card is all you see.
    func plainRow() -> some View {
        listRowBackground(Color.clear).listRowSeparator(.hidden)
    }
}

#Preview("Circle") {
    NavigationStack { CircleView() }.previewApp(.circle)
}

#Preview("Empty") {
    EmptyCirclePreview().previewApp(.circle)
}

private struct EmptyCirclePreview: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack { CircleView() }
            .task {
                // After the preview store has loaded the sample circle.
                try? await Task.sleep(for: .milliseconds(300))
                model.update { $0.contacts = [] }
            }
    }
}
