import RescueMateCore
import SwiftUI

/// Setup step 2: optional medical conditions, allergies, and medications via `TagPicker`,
/// with a plain explanation of who sees them and when plus the emergency sharing switch.
struct SetupMedicalStep: View {
    enum Category: String, CaseIterable, Identifiable {
        case conditions = "Conditions"
        case allergies = "Allergies"
        case medications = "Medications"

        var id: String { rawValue }

        var searchPlaceholder: String {
            switch self {
            case .conditions: "Search or add condition"
            case .allergies: "Search or add allergy"
            case .medications: "Search or add medication"
            }
        }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @Binding var conditionOptions: [String]
    @Binding var selectedConditions: Set<String>
    @Binding var allergyOptions: [String]
    @Binding var selectedAllergies: Set<String>
    @Binding var medicationOptions: [String]
    @Binding var selectedMedications: Set<String>
    @Binding var sharesMedicalDetails: Bool

    @State private var activeCategory: Category = .conditions

    private var selectedSummaryItems: [String] {
        selectedConditions.sorted() + selectedAllergies.sorted() + selectedMedications.sorted()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xl) {
            VStack(alignment: .leading, spacing: Spacing.s) {
                Text("Medical details")
                    .textStyle(.screenTitle)
                    .foregroundStyle(Color.rm.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)

                Text("All optional. Read out in the emergency call and shown in the app to the people alerted, "
                     + "only when an alert goes out.")
                    .textStyle(.callout)
                    .foregroundStyle(Color.rm.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            sharingCard

            categorySwitcher

            if !selectedSummaryItems.isEmpty {
                selectedSummaryBar
            }

            activeTagPicker
        }
    }

    // MARK: - Emergency Sharing Toggle

    private var sharingCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: Spacing.s) {
                Toggle(isOn: $sharesMedicalDetails) {
                    Text("Share these with my circle during an emergency")
                        .textStyle(.headline)
                        .foregroundStyle(Color.rm.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .tint(Color.rm.signal)
                .onChange(of: sharesMedicalDetails) { _, _ in
                    Haptics.shared.selection()
                }

                Text(
                    sharesMedicalDetails
                        ? "Read out in the emergency call and shown in the app to the people alerted."
                        : "Your emergency alerts won't include these details."
                )
                .textStyle(.footnote)
                .foregroundStyle(Color.rm.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Category Switcher

    private var categorySwitcher: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: Spacing.xs))
            : AnyLayout(HStackLayout(spacing: Spacing.xs))

        return layout {
            ForEach(Category.allCases) { category in
                let isSelected = activeCategory == category
                let count = selectedCount(for: category)

                Button {
                    guard activeCategory != category else { return }
                    Haptics.shared.selection()
                    withAnimation(Motion.resolved(Motion.press, reduceMotion: reduceMotion)) {
                        activeCategory = category
                    }
                } label: {
                    HStack(spacing: Spacing.xs) {
                        Text(category.rawValue)
                            .textStyle(.footnote)
                            .foregroundStyle(isSelected ? Color.rm.textPrimary : Color.rm.textSecondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)

                        if count > 0 {
                            Text("\(count)")
                                .textStyle(.telemetry)
                                .foregroundStyle(Color.rm.textPrimary)
                                .contentTransition(.numericText())
                                .padding(.horizontal, Spacing.s)
                                .padding(.vertical, Spacing.xs)
                                .background(Capsule(style: .continuous).fill(Color.rm.lineStrong))
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: Metrics.minHitTarget)
                    .padding(.horizontal, Spacing.s)
                    .background {
                        Capsule(style: .continuous)
                            .fill(isSelected ? Color.rm.lineStrong : .clear)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(category.rawValue)
                .accessibilityValue(count > 0 ? "\(count) selected" : "None selected")
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(Spacing.xs)
        .modifier(SwitcherGlass(isStacked: dynamicTypeSize.isAccessibilitySize))
    }

    private var selectedSummaryBar: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
            Image(systemName: "checkmark.circle.fill")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color.rm.signal)
                .accessibilityHidden(true)

            Text(selectedSummaryItems.joined(separator: " · "))
                .textStyle(.footnote)
                .foregroundStyle(Color.rm.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Selected medical details: \(selectedSummaryItems.joined(separator: ", "))")
    }

    @ViewBuilder
    private var activeTagPicker: some View {
        switch activeCategory {
        case .conditions:
            TagPicker(
                label: Category.conditions.rawValue,
                tags: $conditionOptions,
                selectedTags: $selectedConditions,
                searchPlaceholder: Category.conditions.searchPlaceholder
            )
            .id(Category.conditions)
        case .allergies:
            TagPicker(
                label: Category.allergies.rawValue,
                tags: $allergyOptions,
                selectedTags: $selectedAllergies,
                searchPlaceholder: Category.allergies.searchPlaceholder
            )
            .id(Category.allergies)
        case .medications:
            TagPicker(
                label: Category.medications.rawValue,
                tags: $medicationOptions,
                selectedTags: $selectedMedications,
                searchPlaceholder: Category.medications.searchPlaceholder
            )
            .id(Category.medications)
        }
    }

    private func selectedCount(for category: Category) -> Int {
        switch category {
        case .conditions: selectedConditions.count
        case .allergies: selectedAllergies.count
        case .medications: selectedMedications.count
        }
    }
}

/// The category switcher is a glass capsule; stacked at accessibility sizes it is a rounded card instead, as a
/// capsule three rows tall would read as a pill.
private struct SwitcherGlass: ViewModifier {
    let isStacked: Bool

    func body(content: Content) -> some View {
        if isStacked {
            content.glassSurface(cornerRadius: Radius.card)
        } else {
            content.glassCapsule()
        }
    }
}
