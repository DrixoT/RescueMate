import SwiftUI

/// Searchable chip selector for medical conditions, allergies, and medications (DESIGN.md §6).
/// Supports selected state (icon + tint, never color alone), search filtering, and adding custom tags.
struct TagPicker: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    let label: String
    @Binding var tags: [String]
    @Binding var selectedTags: Set<String>
    var searchPlaceholder: String = "Search or add"
    var allowCustomTags: Bool = true
    var isDisabled: Bool = false
    /// Cap on unselected options shown when the search field is empty; the rest stay reachable by search.
    var maxUnselectedWhenEmpty: Int = 16

    @State private var query = ""

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredTags: [String] {
        guard !trimmedQuery.isEmpty else {
            var visible: [String] = []
            var unselectedCount = 0
            for tag in tags {
                if selectedTags.contains(tag) {
                    visible.append(tag)
                } else if unselectedCount < max(0, maxUnselectedWhenEmpty) {
                    visible.append(tag)
                    unselectedCount += 1
                }
            }
            return visible
        }
        return tags.filter { $0.localizedCaseInsensitiveContains(trimmedQuery) }
    }

    private var hiddenUnselectedCount: Int {
        guard trimmedQuery.isEmpty else { return 0 }
        let totalUnselected = tags.reduce(into: 0) { count, tag in
            if !selectedTags.contains(tag) { count += 1 }
        }
        return max(0, totalUnselected - max(0, maxUnselectedWhenEmpty))
    }

    private var canAddCustomTag: Bool {
        guard allowCustomTags, !trimmedQuery.isEmpty else { return false }
        return !tags.contains { $0.caseInsensitiveCompare(trimmedQuery) == .orderedSame }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            Field(
                label: label,
                text: $query,
                placeholder: searchPlaceholder,
                systemImage: "magnifyingglass",
                isDisabled: isDisabled,
                submitLabel: .done,
                onSubmit: {
                    if canAddCustomTag {
                        addCustomTag()
                    }
                }
            )

            RMFlowLayout(horizontalSpacing: Spacing.s, verticalSpacing: Spacing.s) {
                ForEach(filteredTags, id: \.self) { tag in
                    tagChip(tag: tag, isSelected: selectedTags.contains(tag))
                }

                if canAddCustomTag {
                    addCustomChip(title: trimmedQuery)
                }
            }
            .animation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion), value: filteredTags)
            .animation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion), value: selectedTags)

            if filteredTags.isEmpty && !canAddCustomTag {
                Text("No matching items.")
                    .textStyle(.footnote)
                    .foregroundStyle(Color.rm.textTertiary)
            } else if hiddenUnselectedCount > 0 {
                Text("Search to see \(hiddenUnselectedCount) more \(hiddenUnselectedCount == 1 ? "option" : "options").")
                    .textStyle(.footnote)
                    .foregroundStyle(Color.rm.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .opacity(isDisabled ? Metrics.disabledOpacity : 1.0)
    }

    private func tagChip(tag: String, isSelected: Bool) -> some View {
        Button {
            guard !isDisabled else { return }
            Haptics.shared.selection()
            withAnimation(Motion.resolved(Motion.press, reduceMotion: reduceMotion)) {
                if selectedTags.contains(tag) {
                    selectedTags.remove(tag)
                } else {
                    selectedTags.insert(tag)
                }
            }
        } label: {
            HStack(spacing: Spacing.xs) {
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.rm.pink)
                        .accessibilityHidden(true)
                }
                Text(tag)
                    .textStyle(.footnote)
                    .foregroundStyle(isSelected ? Color.rm.textPrimary : Color.rm.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, Spacing.l)
            .padding(.vertical, Spacing.s)
            .frame(minHeight: Metrics.minHitTarget)
            .background {
                chipBackground(isSelected: isSelected)
            }
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(
                        chipBorderColor(isSelected: isSelected),
                        lineWidth: (isSelected || contrast == .increased) ? Stroke.focus : Stroke.hairline
                    )
            }
        }
        .buttonStyle(ChipButtonStyle())
        .disabled(isDisabled)
        .accessibilityLabel(tag)
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private func addCustomChip(title: String) -> some View {
        Button {
            guard !isDisabled else { return }
            addCustomTag()
        } label: {
            HStack(spacing: Spacing.xs) {
                Image(systemName: "plus")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.rm.pink)
                    .accessibilityHidden(true)
                Text("Add \"\(title)\"")
                    .textStyle(.footnote)
                    .foregroundStyle(Color.rm.textPrimary)
            }
            .padding(.horizontal, Spacing.l)
            .padding(.vertical, Spacing.s)
            .frame(minHeight: Metrics.minHitTarget)
            .background {
                chipBackground(isSelected: true)
            }
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(Color.rm.pink, lineWidth: Stroke.focus)
            }
        }
        .buttonStyle(ChipButtonStyle())
        .disabled(isDisabled)
        .accessibilityLabel("Add \(title)")
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder
    private func chipBackground(isSelected: Bool) -> some View {
        let shape = Capsule(style: .continuous)
        if reduceTransparency {
            shape.fill(Color.rm.ink)
                .overlay {
                    if isSelected {
                        shape.fill(Color.rm.pinkSoft)
                    }
                }
        } else {
            ZStack {
                shape.fill(.thinMaterial)
                shape.fill(Color.rm.inkSurface)
                if isSelected {
                    shape.fill(Color.rm.pinkSoft)
                }
            }
        }
    }

    private func chipBorderColor(isSelected: Bool) -> Color {
        if isSelected { return Color.rm.pink }
        return contrast == .increased ? Color.rm.lineHighContrast : Color.rm.line
    }

    private func addCustomTag() {
        let newTag = trimmedQuery
        guard !newTag.isEmpty else { return }
        Haptics.shared.selection()
        withAnimation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion)) {
            if !tags.contains(where: { $0.caseInsensitiveCompare(newTag) == .orderedSame }) {
                tags.append(newTag)
            }
            selectedTags.insert(newTag)
            query = ""
        }
    }
}

private struct ChipButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? Motion.pressScale : 1.0)
            .animation(Motion.resolved(Motion.press, reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

// MARK: - Native Wrapping Flow Layout

struct RMFlowLayout: Layout {
    var horizontalSpacing: CGFloat = Spacing.s
    var verticalSpacing: CGFloat = Spacing.s

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(
                ProposedViewSize(width: maxWidth.isFinite ? maxWidth : nil, height: nil)
            )
            if currentX > 0 && currentX + size.width > maxWidth {
                currentX = 0
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            rowHeight = max(rowHeight, size.height)
            currentX += size.width + horizontalSpacing
            usedWidth = max(usedWidth, min(currentX - horizontalSpacing, maxWidth))
        }

        return CGSize(width: maxWidth.isFinite ? maxWidth : usedWidth, height: currentY + rowHeight)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(
                ProposedViewSize(width: bounds.width, height: nil)
            )
            if currentX > bounds.minX && currentX + size.width > bounds.maxX {
                currentX = bounds.minX
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: currentX, y: currentY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: size.width, height: size.height)
            )
            rowHeight = max(rowHeight, size.height)
            currentX += size.width + horizontalSpacing
        }
    }
}

#Preview("TagPicker") {
    struct PreviewHost: View {
        @State private var tags = ["Asthma", "Type 1 diabetes", "Penicillin allergy", "Peanut allergy", "Epilepsy", "Pacemaker"]
        @State private var selected: Set<String> = ["Asthma", "Penicillin allergy"]

        var body: some View {
            TagPicker(
                label: "Medical conditions and allergies",
                tags: $tags,
                selectedTags: $selected,
                searchPlaceholder: "Search or add condition"
            )
            .padding(Spacing.gutter)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Color.rm.void)
            .preferredColorScheme(.dark)
        }
    }
    return PreviewHost()
}
