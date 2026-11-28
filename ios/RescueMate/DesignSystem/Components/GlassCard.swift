import SwiftUI

/// Quiet smoked-glass content card (`DESIGN.md` §4, §6).
/// Uses `ink` at 55% over thin material, 1 px `line` border, and 1 px top highlight.
/// Never Liquid Glass, never glows, never drop shadows.
struct GlassCard<Content: View>: View {
    let padding: CGFloat
    let cornerRadius: CGFloat
    let borderColor: Color
    let elevated: Bool
    @ViewBuilder let content: () -> Content

    init(
        padding: CGFloat = Spacing.l,
        cornerRadius: CGFloat = Radius.card,
        borderColor: Color = Color.rm.line,
        elevated: Bool = false,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.padding = padding
        self.cornerRadius = cornerRadius
        self.borderColor = borderColor
        self.elevated = elevated
        self.content = content
    }

    var body: some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(padding)
            .smokedGlass(
                cornerRadius: cornerRadius,
                borderColor: borderColor,
                elevated: elevated
            )
    }
}

#Preview("GlassCard") {
    GlassCard {
        VStack(alignment: .leading, spacing: Spacing.s) {
            TelemetryLabel("Medical summary")
            Text("Type 1 diabetes, carries epinephrine auto-injector.")
                .textStyle(.body)
                .foregroundStyle(Color.rm.textPrimary)
        }
    }
    .padding(Spacing.gutter)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.rm.void)
    .preferredColorScheme(.dark)
}
