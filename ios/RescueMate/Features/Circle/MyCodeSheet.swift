import RescueMateCore
import SwiftUI

/// The user's own code, for someone else to add them to their circle.
struct MyCodeSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var phone = ""
    @State private var phoneError: String?
    @State private var isShown = false

    /// Pixels per QR module, so the code stays sharp at any size it's drawn.
    private let moduleScale: CGFloat = 12

    private var code: ContactCode? {
        guard let user = model.data.user, let name = try? Validation.name(user.name),
              let phone = user.phone, let valid = try? Validation.phone(phone) else { return nil }
        let uid: String? = if case .signedIn(let account) = model.session { account.id } else { nil }
        return ContactCode(name: name, phone: valid, uid: uid)
    }

    var body: some View {
        NavigationStack {
            ScreenScaffold(title: "My code") {
                VStack(alignment: .leading, spacing: Spacing.xxl) {
                    if let code {
                        Text(code.uid != nil
                             ? "They can scan this to add you to their circle, and you'll get their alerts in the app too."
                             : "They can scan this to add you to their circle. It shares your name and number.")
                            .textStyle(.callout)
                            .foregroundStyle(Color.rm.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        plate(for: code)
                    } else {
                        addNumber
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
        }
        .presentationBackground(Color.rm.ink)
        .onAppear {
            withAnimation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion)) { isShown = true }
        }
    }

    /// One glass card: the code on its white plate (kept white so any camera reads it), then whose it is.
    private func plate(for code: ContactCode) -> some View {
        GlassCard(padding: Spacing.s) {
            VStack(spacing: Spacing.l) {
                if let image = code.image(scale: moduleScale) {
                    Image(uiImage: image)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .padding(Spacing.xl)
                        .background(RoundedRectangle(cornerRadius: Radius.concentric(outer: Radius.card,
                                                                                     padding: Spacing.s),
                                                     style: .continuous)
                            .fill(Color.rm.textPrimary))
                        .scaleEffect(isShown || reduceMotion ? 1 : Motion.pressScale)
                        .blur(radius: isShown || reduceMotion ? 0 : Spacing.s)
                        .opacity(isShown ? 1 : 0)
                        .accessibilityLabel("Your RescueMate code")
                }
                VStack(spacing: Spacing.xs) {
                    Text(code.name)
                        .textStyle(.sectionTitle)
                        .foregroundStyle(Color.rm.textPrimary)
                    Text(code.phone)
                        .textStyle(.telemetryLarge)
                        .foregroundStyle(Color.rm.textSecondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.bottom, Spacing.m)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var addNumber: some View {
        VStack(alignment: .leading, spacing: Spacing.xl) {
            Text("Others scan your code to add you to their circle. Add your mobile number to make it: it's how the people who add you can call you.")
                .textStyle(.callout)
                .foregroundStyle(Color.rm.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Field(label: "Your mobile number", text: $phone, placeholder: "+44 7700 900123",
                  helperText: "Include the country code, starting with +.", error: phoneError,
                  systemImage: "phone", keyboardType: .phonePad, textContentType: .telephoneNumber)
            SecondaryButton("Make my code", systemImage: "qrcode", action: saveNumber)
            if model.data.user == nil {
                Text("Add your name under You first.")
                    .textStyle(.footnote)
                    .foregroundStyle(Color.rm.textTertiary)
            }
        }
    }

    private func saveNumber() {
        do {
            let valid = try Validation.phone(phone)
            phoneError = nil
            model.update { $0.user?.phone = valid }
        } catch {
            phoneError = error.message
            Haptics.shared.error()
        }
    }
}

#Preview {
    Color.clear.sheet(isPresented: .constant(true)) { MyCodeSheet() }
        .previewApp(.circle)
}
