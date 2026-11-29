import SwiftUI

/// A glass content surface (`DESIGN.md` §4, §6): Liquid Glass tinted with `ink`, a lit edge, no shadow.
/// `edgeTint` rings the edge with a state colour (amber for needs attention); `interactive` is for a card
/// that is itself pressed.
struct GlassCard<Content: View>: View {
    let padding: CGFloat
    let cornerRadius: CGFloat
    let edgeTint: Color?
    let interactive: Bool
    @ViewBuilder let content: () -> Content

    init(
        padding: CGFloat = Spacing.l,
        cornerRadius: CGFloat = Radius.card,
        edgeTint: Color? = nil,
        interactive: Bool = false,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.padding = padding
        self.cornerRadius = cornerRadius
        self.edgeTint = edgeTint
        self.interactive = interactive
        self.content = content
    }

    var body: some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(padding)
            .glassSurface(cornerRadius: cornerRadius, edgeTint: edgeTint, interactive: interactive)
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
