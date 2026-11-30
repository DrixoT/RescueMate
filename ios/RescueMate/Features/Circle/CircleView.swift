import RescueMateCore
import SwiftUI
import UniformTypeIdentifiers

/// The circle: the people RescueMate alerts, in call order. Hold and drag to reorder, tap to edit, hold for
/// edit, move and remove (with undo); add from Contacts, by hand or by scanning their code.
struct CircleView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var editing: ContactDraft?
    @State private var isShowingCode = false
    @State private var isScanning = false
    @State private var isChoosingSource = false
    @State private var isImporting = false
    @State private var importError: String?
    @State private var removed: Removed?
    @State private var afterScan: ContactDraft?
    /// The person being dragged to a new place, while a drag is in flight.
    @State private var draggingID: String?
    /// Counts reorders, so each one lands with a light tap.
    @State private var reorders = 0

    private struct Removed: Equatable {
        var contact: EmergencyContact
        var index: Int
    }

    /// How long "Undo" stays after a removal.
    private let undoWindow: Duration = .seconds(5)

    private var contacts: [EmergencyContact] { model.data.contacts }
    private var isFull: Bool { contacts.count >= CircleLimit.max }

    var body: some View {
        ScreenScaffold(title: "Your circle") {
            VStack(alignment: .leading, spacing: Spacing.xl) {
                intro
                    .staggerReveal(index: 0)

                if contacts.isEmpty {
                    EmptyState(message: "Add the people you trust. If you need help, RescueMate calls them in order.",
                               actionTitle: "Add a contact", actionSystemImage: "person.badge.plus",
                               isLoading: isImporting) { isChoosingSource = true }
                        .staggerReveal(index: 1)
                } else {
                    people
                    footer
                        .staggerReveal(index: contacts.count + 1)
                }

                if let importError {
                    Label(importError, systemImage: "exclamationmark.triangle.fill")
                        .textStyle(.footnote)
                        .foregroundStyle(Color.rm.amber)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .overlay(alignment: .bottom) { undoBar }
        // Tab roots carry no navigation bar, so the title sits at the same height on Circle, Assist and You.
        .toolbar(.hidden, for: .navigationBar)
        .sensoryFeedback(.impact(weight: .light), trigger: reorders)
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

    private var intro: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            // Two equal ways to link: scan theirs (they're alerted in the app), share yours (you join theirs).
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: Spacing.s))
                : AnyLayout(HStackLayout(spacing: Spacing.s))
            layout {
                codeCapsule("Scan a code", systemImage: "qrcode.viewfinder",
                            hint: "Scan someone's RescueMate code to add them, or to alert them in the app too.") {
                    isScanning = true
                }
                codeCapsule("Share my code", systemImage: "qrcode",
                            hint: "Shows your code so someone can add you to their circle.") {
                    isShowingCode = true
                }
            }
            Text(contacts.count > 1
                 ? "We call in this order, then text everyone your location. Hold and drag to reorder."
                 : "If you need help, we call your circle in order and text everyone your location.")
                .textStyle(.callout)
                .foregroundStyle(Color.rm.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func codeCapsule(_ title: String, systemImage: String, hint: String,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Spacing.s) {
                Image(systemName: systemImage)
                    .font(.callout.weight(.semibold))
                    .accessibilityHidden(true)
                Text(title)
                    .textStyle(.headline)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(Color.rm.textPrimary)
            .padding(.horizontal, Spacing.l)
            .padding(.vertical, Spacing.s)
            .frame(maxWidth: .infinity, minHeight: Metrics.minHitTarget)
            .glassCapsule(interactive: true)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityHint(hint)
    }

    /// Everyone in the call order on one glass surface, divided by hairlines. Hold a row to lift it; the
    /// others make room on the `fluid` spring as it passes over them.
    private var people: some View {
        GlassCard(padding: 0) {
            VStack(spacing: 0) {
                ForEach(Array(contacts.enumerated()), id: \.element.id) { index, contact in
                    row(contact, at: index)
                        .overlay(alignment: .top) {
                            if index > 0 {
                                Rectangle()
                                    .fill(Color.rm.line)
                                    .frame(height: Stroke.hairline)
                                    .padding(.horizontal, Spacing.l)
                                    .accessibilityHidden(true)
                            }
                        }
                        .staggerReveal(index: index + 1)
                }
            }
        }
        .animation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion), value: contacts.map(\.id))
    }

    private func row(_ contact: EmergencyContact, at index: Int) -> some View {
        CircleContactRow(
            contact: contact,
            index: index,
            onEdit: { editing = .editing(contact) },
            onMove: { moveBy(contact, $0) },
            onRemove: { remove(contact) },
            isEmbedded: true,
            onScan: { isScanning = true }
        )
        .contextMenu {
            Button("Edit", systemImage: "pencil") { editing = .editing(contact) }
            Button("Scan their code", systemImage: "qrcode.viewfinder") { isScanning = true }
            if index > 0 {
                Button("Move up", systemImage: "arrow.up") { moveBy(contact, -1) }
            }
            if index < contacts.count - 1 {
                Button("Move down", systemImage: "arrow.down") { moveBy(contact, 1) }
            }
            Button("Remove", systemImage: "trash", role: .destructive) { remove(contact) }
        }
        .onDrag {
            draggingID = contact.id
            return NSItemProvider(object: contact.id as NSString)
        } preview: {
            CircleContactRow(contact: contact, index: index, onEdit: {}, onMove: { _ in }, onRemove: {},
                             isEmbedded: true)
                .background(Color.rm.ink, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        }
        .onDrop(of: [.text], delegate: ReorderDrop(over: contact.id, dragging: $draggingID) { dragged, over in
            move(dragged, over: over)
        })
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
                // Interactive glass carries the press, so the label adds no scale of its own.
                GlassCard(padding: 0, interactive: true) {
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
                                .accessibilityHidden(true)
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
                        .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, Spacing.l)
                    .padding(.vertical, Spacing.m)
                }
                .contentShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            }
            .buttonStyle(.plain)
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
            .glassSurface(cornerRadius: Radius.card, interactive: true)
            .padding(.horizontal, Spacing.gutter)
            .padding(.bottom, Spacing.s)
            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            .accessibilityElement(children: .contain)
        }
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
        reorders += 1
        model.update { $0.contacts.move(fromOffsets: source, toOffset: destination) }
    }

    /// Puts the dragged person in the place of the one they're over.
    private func move(_ id: String, over targetID: String) {
        guard let from = contacts.firstIndex(where: { $0.id == id }),
              let to = contacts.firstIndex(where: { $0.id == targetID }), from != to else { return }
        move(from: [from], to: to > from ? to + 1 : to)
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

/// Moves the lifted person into each row they pass over, so the order changes under the finger and the
/// drop only lets go.
private struct ReorderDrop: DropDelegate {
    let over: String
    @Binding var dragging: String?
    let move: (_ dragged: String, _ over: String) -> Void

    // ponytail: `dragging` is only cleared by a drop on a row; a drag cancelled elsewhere leaves it set until
    // the next drag replaces it, which matters only if text from another app is dropped on a row meanwhile.
    func validateDrop(info: DropInfo) -> Bool { dragging != nil }

    func dropEntered(info: DropInfo) {
        guard let dragging, dragging != over else { return }
        move(dragging, over)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        return true
    }
}

/// One person in the call order, drawn the same on the Circle tab and in setup: position, who they are,
/// and the drag handle. Tap edits; VoiceOver can move them up or down, or remove them.
struct CircleContactRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let contact: EmergencyContact
    let index: Int
    let onEdit: () -> Void
    /// -1 moves up one place, 1 moves down one.
    let onMove: (Int) -> Void
    let onRemove: () -> Void
    /// Drawn flat, for a row inside a glass group; otherwise the row is its own glass card.
    var isEmbedded = false
    /// Scanning this person's code links them, so they are alerted in the app too. Offered on rows that
    /// aren't linked yet.
    var onScan: (() -> Void)? = nil

    private var isLinked: Bool {
        guard let uid = contact.linkedUID else { return false }
        return ArmPayload.Contact.acceptsUID(uid)
    }

    /// Every row says how this person is reached: in the app as well (linked by their code), or not.
    private var linkDetail: String { isLinked ? "Also alerted in the app." : "Texts and calls only." }

    private var scanLabel: String { "Scan \(EmergencyHelpers.firstName(of: contact.name))'s code" }

    var body: some View {
        Group {
            if isEmbedded {
                row
            } else {
                GlassCard(padding: 0) { row }
            }
        }
        .contentShape(.dragPreview, previewShape)
        .contentShape(.contextMenuPreview, previewShape)
    }

    private var row: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Spacing.m) {
                editButton
                Image(systemName: "line.3.horizontal")
                    .font(.body.weight(.medium))
                    .foregroundStyle(Color.rm.textTertiary)
                    .accessibilityHidden(true)
            }
            // On its own line under "Texts and calls only.", aligned with the words, so the row keeps its width.
            if let onScan, !isLinked, !dynamicTypeSize.isAccessibilitySize {
                scanButton(onScan)
                    .padding(.leading, Spacing.l + Spacing.m)
                    .padding(.top, -Spacing.s)
                    .padding(.bottom, Spacing.xs)
            }
        }
        .padding(.horizontal, Spacing.l)
    }

    private var editButton: some View {
            Button(action: onEdit) {
                content.contentShape(Rectangle())
            }
            .buttonStyle(PressableCardStyle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([contact.name, contact.relationship, linkDetail]
                .filter { !$0.isEmpty }.joined(separator: ", "))
            .accessibilityValue(index == 0 ? "Called first" : "Called number \(index + 1)")
            .accessibilityHint("Double-tap to edit.")
            .accessibilityAction(named: "Move up") { onMove(-1) }
            .accessibilityAction(named: "Move down") { onMove(1) }
            .accessibilityAction(named: "Remove") { onRemove() }
            .accessibilityActions {
                if let onScan, !isLinked { Button(scanLabel, action: onScan) }
            }
    }

    /// A small capsule; at accessibility sizes it is left out (the action stays in the menu and VoiceOver).
    private func scanButton(_ onScan: @escaping () -> Void) -> some View {
        Button(action: onScan) {
            // A small capsule to see, a full 44 pt target to touch.
            Label("Scan code", systemImage: "qrcode.viewfinder")
                .textStyle(.footnote)
                .foregroundStyle(Color.rm.textPrimary)
                .padding(.horizontal, Spacing.m)
                .padding(.vertical, Spacing.xs)
                .background(Capsule(style: .continuous).fill(Color.rm.neutralSoft))
                .frame(minHeight: Metrics.minHitTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(scanLabel)
    }

    private var previewShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: isEmbedded ? Radius.control : Radius.card, style: .continuous)
    }

    private var content: some View {
        // ContactRow brings its own vertical padding when embedded.
        HStack(spacing: Spacing.m) {
            Text("\(index + 1)")
                .textStyle(.telemetryLarge)
                .foregroundStyle(index == 0 ? Color.rm.textPrimary : Color.rm.textTertiary)
                .contentTransition(.numericText(value: Double(index)))
                .frame(minWidth: Spacing.l)
            ContactRow(name: contact.name, relationship: contact.relationship, statusDetail: linkDetail,
                       isEmbedded: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Press feedback for whole-card buttons: scale 0.97 on the press spring.
struct PressableCardStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? Motion.pressScale : 1)
            .opacity(configuration.isPressed ? Metrics.pressedOpacity : 1)
            .animation(Motion.resolved(Motion.press, reduceMotion: reduceMotion), value: configuration.isPressed)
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
