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
        .onAppear {
            if let birthDate, let date = Self.date(from: birthDate) {
                pickerDate = date
            }
        }
    }

    // MARK: - Date of Birth (Optional)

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
                    HStack(spacing: Spacing.m) {
                        Image(systemName: "calendar")
                            .font(.body.weight(.regular))
                            .foregroundStyle(birthDate == nil ? Color.rm.textTertiary : Color.rm.textPrimary)
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: Spacing.xs) {
                            Text(formattedBirthDate ?? "Not set")
                                .textStyle(.body)
                                .foregroundStyle(birthDate == nil ? Color.rm.textTertiary : Color.rm.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer(minLength: Spacing.s)

                        if birthDate != nil {
                            Button {
                                Haptics.shared.selection()
                                withAnimation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion)) {
                                    birthDate = nil
                                    birthDateError = nil
                                    isPickingDate = false
                                }
                            } label: {
                                Text("Clear")
                                    .textStyle(.footnote)
                                    .foregroundStyle(Color.rm.textTertiary)
                                    .frame(minWidth: Metrics.minHitTarget, minHeight: Metrics.minHitTarget)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Clear date of birth")
                        }

                        Button {
                            Haptics.shared.selection()
                            withAnimation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion)) {
                                if !isPickingDate {
                                    if let existing = birthDate, let date = Self.date(from: existing) {
                                        pickerDate = date
                                    } else {
                                        pickerDate = Self.defaultPickerDate
                                        birthDate = Self.birthDate(from: pickerDate)
                                    }
                                    birthDateError = nil
                                }
                                isPickingDate.toggle()
                            }
                        } label: {
                            Text(isPickingDate ? "Done" : (birthDate == nil ? "Add" : "Change"))
                                .textStyle(.footnote)
                                .foregroundStyle(Color.rm.textPrimary)
                                .padding(.horizontal, Spacing.m)
                                .frame(minHeight: Metrics.minHitTarget)
                                .background(Capsule(style: .continuous).fill(Color.rm.neutralSoft))
                                .overlay {
                                    Capsule(style: .continuous)
                                        .strokeBorder(Color.rm.lineStrong, lineWidth: Stroke.hairline)
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isPickingDate ? "Finish choosing date of birth" : "Choose date of birth")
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
                        .onChange(of: pickerDate) { _, newValue in
                            birthDate = Self.birthDate(from: newValue)
                            birthDateError = nil
                        }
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
        return date.formatted(.dateTime.day().month(.wide).year())
    }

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
