import SwiftUI

/// Smoked-glass text field with label above in `footnote` and error below in `amber` with an icon.
/// Never uses placeholder text as a substitute for a visible label (DESIGN.md §6, §8, §9).
struct Field<TrailingAccessory: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @FocusState private var isFocused: Bool

    let label: String
    @Binding var text: String
    var placeholder: String = ""
    var helperText: String? = nil
    var error: String? = nil
    var systemImage: String? = nil
    var isSecure: Bool = false
    var isLoading: Bool = false
    var isDisabled: Bool = false
    var keyboardType: UIKeyboardType = .default
    var textContentType: UITextContentType? = nil
    var submitLabel: SubmitLabel = .done
    var onSubmit: (() -> Void)? = nil
    private let hasTrailingAccessory: Bool
    private let trailingAccessory: TrailingAccessory

    init(
        label: String,
        text: Binding<String>,
        placeholder: String = "",
        helperText: String? = nil,
        error: String? = nil,
        systemImage: String? = nil,
        isSecure: Bool = false,
        isLoading: Bool = false,
        isDisabled: Bool = false,
        keyboardType: UIKeyboardType = .default,
        textContentType: UITextContentType? = nil,
        submitLabel: SubmitLabel = .done,
        onSubmit: (() -> Void)? = nil,
        @ViewBuilder trailingAccessory: () -> TrailingAccessory
    ) {
        self.label = label
        self._text = text
        self.placeholder = placeholder
        self.helperText = helperText
        self.error = error
        self.systemImage = systemImage
        self.isSecure = isSecure
        self.isLoading = isLoading
        self.isDisabled = isDisabled
        self.keyboardType = keyboardType
        self.textContentType = textContentType
        self.submitLabel = submitLabel
        self.onSubmit = onSubmit
        self.hasTrailingAccessory = true
        self.trailingAccessory = trailingAccessory()
    }

    private var hasError: Bool {
        if let error {
            return !error.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return false
    }

    private var borderColor: Color {
        if hasError { return Color.rm.amber }
        if isFocused { return contrast == .increased ? Color.rm.textPrimary : Color.rm.lineStrong }
        return Color.rm.line
    }

    private var borderWidth: CGFloat {
        (isFocused || hasError) ? Stroke.focus : Stroke.hairline
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text(label)
                .textStyle(.footnote)
                .foregroundStyle(hasError ? Color.rm.amber : Color.rm.textSecondary)

            HStack(spacing: Spacing.m) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.body.weight(.regular))
                        .foregroundStyle(
                            hasError
                                ? Color.rm.amber
                                : (isFocused ? Color.rm.textPrimary : Color.rm.textTertiary)
                        )
                        .accessibilityHidden(true)
                }

                inputControl
                    .textStyle(.body)
                    .foregroundStyle(Color.rm.textPrimary)
                    .tint(Color.rm.pink)
                    .keyboardType(keyboardType)
                    .textContentType(textContentType)
                    .submitLabel(submitLabel)
                    .focused($isFocused)
                    .disabled(isDisabled || isLoading)
                    .onSubmit { onSubmit?() }

                if isLoading {
                    ProgressView()
                        .tint(Color.rm.textSecondary)
                } else if !text.isEmpty && isFocused && !isDisabled {
                    Button {
                        text = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.callout)
                            .foregroundStyle(Color.rm.textTertiary)
                            .frame(minWidth: Metrics.minHitTarget, minHeight: Metrics.minHitTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear \(label)")
                }

                if hasTrailingAccessory {
                    trailingAccessory
                }
            }
            .padding(.leading, Spacing.l)
            .padding(
                .trailing,
                (hasTrailingAccessory || (!text.isEmpty && isFocused && !isDisabled && !isLoading))
                    ? Spacing.xs
                    : Spacing.l
            )
            .frame(minHeight: Metrics.fieldHeight)
            .smokedGlass(
                cornerRadius: Radius.control,
                borderColor: borderColor,
                borderWidth: borderWidth,
                elevated: isFocused
            )
            .opacity(isDisabled ? Metrics.disabledOpacity : 1.0)
            .animation(Motion.resolved(Motion.press, reduceMotion: reduceMotion), value: isFocused)

            if hasError, let error {
                HStack(alignment: .top, spacing: Spacing.s) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.rm.amber)
                        .accessibilityHidden(true)
                    Text(error)
                        .textStyle(.footnote)
                        .foregroundStyle(Color.rm.amber)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .transition(.opacity)
            } else if let helperText {
                Text(helperText)
                    .textStyle(.footnote)
                    .foregroundStyle(Color.rm.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .animation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion), value: hasError)
        .accessibilityElement(children: .contain)
        .accessibilityHint(hasError ? (error ?? "") : (helperText ?? ""))
    }

    @ViewBuilder
    private var inputControl: some View {
        let promptText = Text(placeholder).foregroundStyle(Color.rm.textTertiary)
        if isSecure {
            SecureField(label, text: $text, prompt: promptText)
                .accessibilityLabel(label)
        } else {
            TextField(label, text: $text, prompt: promptText)
                .accessibilityLabel(label)
        }
    }
}

extension Field where TrailingAccessory == EmptyView {
    init(
        label: String,
        text: Binding<String>,
        placeholder: String = "",
        helperText: String? = nil,
        error: String? = nil,
        systemImage: String? = nil,
        isSecure: Bool = false,
        isLoading: Bool = false,
        isDisabled: Bool = false,
        keyboardType: UIKeyboardType = .default,
        textContentType: UITextContentType? = nil,
        submitLabel: SubmitLabel = .done,
        onSubmit: (() -> Void)? = nil
    ) {
        self.label = label
        self._text = text
        self.placeholder = placeholder
        self.helperText = helperText
        self.error = error
        self.systemImage = systemImage
        self.isSecure = isSecure
        self.isLoading = isLoading
        self.isDisabled = isDisabled
        self.keyboardType = keyboardType
        self.textContentType = textContentType
        self.submitLabel = submitLabel
        self.onSubmit = onSubmit
        self.hasTrailingAccessory = false
        self.trailingAccessory = EmptyView()
    }
}

#Preview("Field") {
    struct PreviewHost: View {
        @State private var name = "Maya Patel"
        @State private var phone = "555"
        @State private var notes = ""

        var body: some View {
            VStack(spacing: Spacing.xl) {
                Field(label: "Full name", text: $name, placeholder: "Enter full name", systemImage: "person")
                Field(
                    label: "Phone number",
                    text: $phone,
                    placeholder: "+1 (555) 014-8821",
                    error: "Enter a full mobile number with area code.",
                    systemImage: "phone",
                    keyboardType: .phonePad
                )
                Field(
                    label: "Medical note",
                    text: $notes,
                    placeholder: "Optional details",
                    helperText: "Shared only during an active alert.",
                    isDisabled: true
                )
            }
            .padding(Spacing.gutter)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.rm.void)
            .preferredColorScheme(.dark)
        }
    }
    return PreviewHost()
}
