import RescueMateCore
import SwiftUI

/// Setup step 1: identity details (full name, optional date of birth, optional blood type).
struct SetupYouStep: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @Binding var fullName: String
    @Binding var birthDate: BirthDate?
    @Binding var bloodType: BloodType?
    @Binding var nameError: String?
    @Binding var birthDateError: String?

    @State private var isPickingDate = false
    @State private var pickerDate: Date = Self.defaultPickerDate

    private var dateRange: ClosedRange<Date> {
        let now = Date()
        let calendar = Calendar(identifier: .gregorian)
        let earliest = calendar.date(byAdding: .year, value: -150, to: now) ?? now
        return earliest...now
    }

    private var bloodTypeColumns: [GridItem] {
        let count = dynamicTypeSize.isAccessibilitySize ? 2 : 4
        return Array(repeating: GridItem(.flexible(), spacing: Spacing.s), count: count)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xl) {
            VStack(alignment: .leading, spacing: Spacing.s) {
                Text("About you")
                    .textStyle(.screenTitle)
                    .foregroundStyle(Color.rm.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)

                Text("Used to identify you if RescueMate needs to alert your circle or responders.")
                    .textStyle(.callout)
                    .foregroundStyle(Color.rm.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Field(
                label: "Full name",
                text: $fullName,
                placeholder: "Alex Rivera",
                error: nameError,
                systemImage: "person",
                textContentType: .name,
                submitLabel: .done
            )
            .onChange(of: fullName) { _, _ in
                if nameError != nil { nameError = nil }
            }

            dateOfBirthSection
            bloodTypeSection
        }
    }

    // MARK: - Date of Birth (Optional)

    /// The wheel's value is a draft: nothing reaches `birthDate` until "Done", so opening the picker
    /// and leaving never saves a date the person didn't choose.
    private var dateOfBirthSection: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack {
                Text("Date of birth")
                    .textStyle(.footnote)
                    .foregroundStyle(birthDateError != nil ? Color.rm.amber : Color.rm.textSecondary)
                Spacer(minLength: Spacing.s)
                Text("Optional")
                    .textStyle(.footnote)
                    .foregroundStyle(Color.rm.textTertiary)
            }

            GlassCard(
                padding: Spacing.l,
                borderColor: birthDateError != nil ? Color.rm.amber : Color.rm.line
            ) {
                VStack(alignment: .leading, spacing: Spacing.m) {
                    let rowLayout = dynamicTypeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: Spacing.m))
                        : AnyLayout(HStackLayout(spacing: Spacing.m))

                    rowLayout {
                        HStack(spacing: Spacing.m) {
                            Image(systemName: "calendar")
                                .font(.body.weight(.regular))
                                .foregroundStyle(birthDate == nil ? Color.rm.textTertiary : Color.rm.textPrimary)
                                .accessibilityHidden(true)

                            Text(formattedBirthDate ?? "Not set")
                                .textStyle(.body)
                                .foregroundStyle(birthDate == nil ? Color.rm.textTertiary : Color.rm.textPrimary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("Date of birth, \(formattedBirthDate ?? "not set")")

                        if !dynamicTypeSize.isAccessibilitySize {
                            Spacer(minLength: Spacing.s)
                        }

                        HStack(spacing: Spacing.s) {
                            if isPickingDate {
                                dateTextButton("Cancel", accessibilityLabel: "Cancel choosing date of birth") {
                                    isPickingDate = false
                                }
                            } else if birthDate != nil {
                                dateTextButton("Clear", accessibilityLabel: "Clear date of birth") {
                                    birthDate = nil
                                    birthDateError = nil
                                }
                            }

                            dateCapsuleButton
                        }
                    }

                    if isPickingDate {
                        Divider()
                            .overlay(Color.rm.line)

                        DatePicker(
                            "Date of birth",
                            selection: $pickerDate,
                            in: dateRange,
                            displayedComponents: .date
                        )
                        .datePickerStyle(.wheel)
                        .labelsHidden()
                        .frame(maxWidth: .infinity)
                        .transition(.opacity)
                    }
                }
            }

            if let birthDateError {
                HStack(alignment: .top, spacing: Spacing.s) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.rm.amber)
                        .accessibilityHidden(true)
                    Text(birthDateError)
                        .textStyle(.footnote)
                        .foregroundStyle(Color.rm.amber)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .transition(.opacity)
            }
        }
    }

    /// "Add" / "Change" opens the wheel on the saved date (or a neutral starting point); "Done" saves it.
    private var dateCapsuleButton: some View {
        Button {
            Haptics.shared.selection()
            withAnimation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion)) {
                if isPickingDate {
                    birthDate = Self.birthDate(from: pickerDate)
                    birthDateError = nil
                } else {
                    pickerDate = birthDate.flatMap(Self.date(from:)) ?? Self.defaultPickerDate
                }
                isPickingDate.toggle()
            }
        } label: {
            Text(isPickingDate ? "Done" : (birthDate == nil ? "Add" : "Change"))
                .textStyle(.footnote)
                .foregroundStyle(Color.rm.textPrimary)
                .lineLimit(1)
                .padding(.horizontal, Spacing.m)
                .frame(minHeight: Metrics.minHitTarget)
                .background(Capsule(style: .continuous).fill(Color.rm.neutralSoft))
                .overlay {
                    Capsule(style: .continuous)
                        .strokeBorder(Color.rm.lineStrong, lineWidth: Stroke.hairline)
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isPickingDate ? "Save date of birth" : "Choose date of birth")
    }

    private func dateTextButton(
        _ title: String,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            Haptics.shared.selection()
            withAnimation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion)) { action() }
        } label: {
            Text(title)
                .textStyle(.footnote)
                .foregroundStyle(Color.rm.textTertiary)
                .lineLimit(1)
                .frame(minWidth: Metrics.minHitTarget, minHeight: Metrics.minHitTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }

    // MARK: - Blood Type (Optional)

    private var bloodTypeSection: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack {
                Text("Blood type")
                    .textStyle(.footnote)
                    .foregroundStyle(Color.rm.textSecondary)
                Spacer(minLength: Spacing.s)
                Text("Optional")
                    .textStyle(.footnote)
                    .foregroundStyle(Color.rm.textTertiary)
            }

            LazyVGrid(columns: bloodTypeColumns, spacing: Spacing.s) {
                ForEach(MedicalOptions.bloodTypes, id: \.self) { type in
                    bloodTypeChip(type)
                }
            }
        }
    }

    private func bloodTypeChip(_ type: BloodType) -> some View {
        let isSelected = bloodType == type
        let shape = RoundedRectangle(cornerRadius: Radius.control, style: .continuous)

        return Button {
            Haptics.shared.selection()
            withAnimation(Motion.resolved(Motion.press, reduceMotion: reduceMotion)) {
                bloodType = isSelected ? nil : type
            }
        } label: {
            HStack(spacing: Spacing.xs) {
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.rm.pink)
                        .accessibilityHidden(true)
                }
                Text(type.rawValue)
                    .textStyle(.headline)
                    .foregroundStyle(isSelected ? Color.rm.textPrimary : Color.rm.textSecondary)
            }
            .frame(maxWidth: .infinity, minHeight: Metrics.minHitTarget)
            .padding(.horizontal, Spacing.s)
            .background {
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
            .overlay {
                shape.strokeBorder(
                    isSelected
                        ? Color.rm.pink
                        : (contrast == .increased ? Color.rm.lineHighContrast : Color.rm.line),
                    lineWidth: (isSelected || contrast == .increased) ? Stroke.focus : Stroke.hairline
                )
            }
            .clipShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Blood type \(type.rawValue)")
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    // MARK: - Date Formatting Helpers

    private var formattedBirthDate: String? {
        guard let birthDate, let date = Self.date(from: birthDate) else { return nil }
        return date.formatted(.dateTime.month(.abbreviated).day().year())
    }

    /// Where the wheel starts when no date is saved. Never saved on its own.
    private static var defaultPickerDate: Date {
        var components = DateComponents()
        components.year = 1995
        components.month = 1
        components.day = 1
        return Calendar(identifier: .gregorian).date(from: components) ?? Date()
    }

    static func birthDate(from date: Date) -> BirthDate {
        let components = Calendar(identifier: .gregorian).dateComponents([.day, .month, .year], from: date)
        return BirthDate(
            day: components.day ?? 1,
            month: components.month ?? 1,
            year: components.year ?? 1995
        )
    }

    static func date(from birthDate: BirthDate) -> Date? {
        let components = DateComponents(year: birthDate.year, month: birthDate.month, day: birthDate.day)
        return Calendar(identifier: .gregorian).date(from: components)
    }
}
