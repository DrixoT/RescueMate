import SwiftUI

/// Version, what RescueMate keeps and where, what it is not, and the font licence.
struct AboutView: View {
    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "Version \(short) (\(build))"
    }

    var body: some View {
        ScreenScaffold(title: "About") {
            VStack(alignment: .leading, spacing: Spacing.l) {
                GlassCard(padding: Spacing.xl) {
                    VStack(alignment: .leading, spacing: Spacing.m) {
                        Wordmark()
                        Text(version)
                            .textStyle(.telemetryLarge)
                            .foregroundStyle(Color.rm.textTertiary)
                    }
                }
                .staggerReveal(index: 0)

                section("Not an emergency service", systemImage: "phone.badge.waveform",
                        "RescueMate alerts the people you choose. It doesn't contact emergency services for you. "
                        + "If you're in danger, call your local emergency number.")
                    .staggerReveal(index: 1)

                section("Your privacy", systemImage: "lock",
                        "Your medical details and circle are kept on this iPhone and backed up to your account. "
                        + "Your location goes to your circle only during an emergency, with your medical details if "
                        + "you choose to share them.")
                    .staggerReveal(index: 2)

                GlassCard {
                    VStack(alignment: .leading, spacing: Spacing.s) {
                        Label("Open-source licences", systemImage: "doc.text")
                            .textStyle(.headline)
                            .foregroundStyle(Color.rm.textPrimary)
                        Text("Orbitron, copyright 2018 The Orbitron Project Authors, is used under the SIL Open Font "
                             + "License, Version 1.1.")
                            .textStyle(.footnote)
                            .foregroundStyle(Color.rm.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let url = URL(string: "https://openfontlicense.org/open-font-license-official-text/") {
                            Link(destination: url) {
                                Label("Read the licence", systemImage: "arrow.up.right")
                                    .textStyle(.headline)
                                    .foregroundStyle(Color.rm.textSecondary)
                                    .frame(minHeight: Metrics.minHitTarget)
                            }
                        }
                    }
                }
                .staggerReveal(index: 3)
            }
        }
        .eclipse(.ambient)
    }

    private func section(_ title: String, systemImage: String, _ body: String) -> some View {
        GlassCard {
            VStack(alignment: .leading, spacing: Spacing.s) {
                Label(title, systemImage: systemImage)
                    .textStyle(.headline)
                    .foregroundStyle(Color.rm.textPrimary)
                Text(body)
                    .textStyle(.footnote)
                    .foregroundStyle(Color.rm.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    NavigationStack { AboutView() }.previewApp(.you)
}
