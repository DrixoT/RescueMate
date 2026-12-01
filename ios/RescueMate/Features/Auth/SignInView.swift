import RescueMateCore
import SwiftUI

/// Account sign-in under the hero orb (DESIGN.md §7.2). The email steps hand the Eclipse back to the
/// ambient sky so the form has the screen.
/// Supports Sign in with Apple, Continue with Google, and a two-step email flow
/// (email, then password shared across sign-in, account creation, and password reset).
struct SignInView: View {
    enum Step: Equatable {
        case providers
        case email
        case password
        case forgotPassword
    }

    enum EmailMode: String, CaseIterable, Identifiable {
        case signIn = "Sign in"
        case createAccount = "Create account"

        var id: String { rawValue }
    }

    private enum ActiveProvider: Equatable {
        case apple
        case google
        case email
        case reset
    }

    private enum LegalDocument: String, Identifiable {
        case terms = "Terms of Service"
        case privacy = "Privacy Policy"

        var id: String { rawValue }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var step: Step
    @State private var emailMode: EmailMode
    @State private var email = ""
    @State private var password = ""
    @State private var confirmPassword = ""
    @State private var showPassword = false

    @State private var emailError: String?
    @State private var passwordError: String?
    @State private var confirmPasswordError: String?
    @State private var bannerError: String?
    @State private var resetStatusMessage: String?
    @State private var resetSentTo: String?
    @State private var isSendingReset = false

    @State private var loadingProvider: ActiveProvider?
    @State private var presentedLegal: LegalDocument?
    @State private var isAdvancing = true

    init(initialStep: Step? = nil, initialEmailMode: EmailMode? = nil) {
        let launch = Self.launchState()
        _step = State(initialValue: initialStep ?? launch.step ?? .providers)
        _emailMode = State(initialValue: initialEmailMode ?? launch.mode ?? .signIn)
    }

    private var isBusy: Bool {
        loadingProvider != nil
    }

    private var stepTransition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        let insertionEdge: Edge = isAdvancing ? .trailing : .leading
        let removalEdge: Edge = isAdvancing ? .leading : .trailing
        return .asymmetric(
            insertion: .move(edge: insertionEdge).combined(with: .opacity),
            removal: .move(edge: removalEdge).combined(with: .opacity)
        )
    }

    /// The orb is the providers screen's hero. At accessibility sizes, and on the form steps, it gives way to
    /// the calm sky so no text or field ever sits on its rim.
    private var eclipseState: EclipseState {
        step == .providers && !dynamicTypeSize.isAccessibilitySize ? .hero : .ambient
    }

    var body: some View {
        ZStack {
            switch step {
            case .providers:
                providersView
                    .transition(stepTransition)
            case .email:
                formStep(emailStepView)
                    .transition(stepTransition)
            case .password:
                formStep(passwordStepView)
                    .transition(stepTransition)
            case .forgotPassword:
                formStep(forgotPasswordView)
                    .transition(stepTransition)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion), value: step)
        .eclipse(eclipseState)
        .sheet(item: $presentedLegal) { doc in
            LegalSummarySheet(
                title: doc.rawValue,
                sections: doc == .terms ? LegalCopy.terms : LegalCopy.privacy
            )
            .preferredColorScheme(.dark)
        }
    }

    // MARK: - Top Bar

    /// A form step under its back bar. The providers screen has no bar: the orb and the brand line lead it.
    private func formStep(_ content: some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            topBar
            content
        }
    }

    private var topBar: some View {
        HStack(spacing: Spacing.m) {
            Button {
                navigateBack()
            } label: {
                HStack(spacing: Spacing.xs) {
                    Image(systemName: "chevron.left")
                        .font(.body.weight(.semibold))
                        .accessibilityHidden(true)
                    Text("Back")
                        .textStyle(.headline)
                }
                .foregroundStyle(Color.rm.textSecondary)
                .frame(minHeight: Metrics.minHitTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isBusy)
            .accessibilityLabel("Back")
            .accessibilityHint("Returns to the previous sign-in step")

            Spacer(minLength: Spacing.s)

            Wordmark(showText: false)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, Spacing.gutter)
        .padding(.top, Spacing.l)
        .padding(.bottom, Spacing.m)
        .background(alignment: .top) {
            EclipseScrim(placement: .top)
                .frame(height: Metrics.scrimEdgeHeight)
                .ignoresSafeArea(edges: .top)
        }
    }

    // MARK: - Step 1: Providers

    /// Frame B8: the orb high on the screen, the brand line and the why below its rim, then the three ways
    /// in and the legal links. The outer reader keeps the real safe-area insets; the inner one fills the
    /// screen, so its size is the Eclipse's own and the words start below the rim on every iPhone.
    private var providersView: some View {
        GeometryReader { safe in
            let insets = safe.safeAreaInsets
            providersLayout(topSafe: insets.top, bottomSafe: insets.bottom)
        }
    }

    private func providersLayout(topSafe: CGFloat, bottomSafe: CGFloat) -> some View {
        GeometryReader { screen in
            let rimBottom = EclipseGeometry.heroOrbCenter(in: screen.size).y
                + EclipseGeometry.heroOrbDiameter(in: screen.size) / 2
            let wordsTop = dynamicTypeSize.isAccessibilitySize ? topSafe + Spacing.l : rimBottom + Spacing.xxl

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    VStack(spacing: Spacing.m) {
                        TelemetryLabel("RescueMate", large: true, color: Color.rm.textSecondary)
                            .accessibilityAddTraits(.isHeader)

                        Text("Sign in to stay protected")
                            .textStyle(.screenTitle)
                            .foregroundStyle(Color.rm.textPrimary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)

                        Text("Your medical details and circle stay backed up if you switch phones.")
                            .textStyle(.body)
                            .foregroundStyle(Color.rm.textSecondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity)

                    VStack(spacing: Spacing.m) {
                        if !model.isOnline {
                            offlineNotice
                        }

                        // A sign-out that could not erase everything says so here, where the phone lands.
                        if let storageProblem = model.storageProblem {
                            errorNotice(storageProblem)
                        }

                        if let bannerError {
                            errorNotice(bannerError)
                        }
                    }
                    .padding(.top, Spacing.xl)

                    Spacer(minLength: Spacing.section)

                    VStack(spacing: Spacing.m) {
                        AppleSignInButton(
                            isLoading: loadingProvider == .apple,
                            isDisabled: (isBusy && loadingProvider != .apple) || !model.isOnline
                        ) {
                            Task { await signIn(provider: .apple) { try await model.env.auth.signInWithApple() } }
                        }

                        SecondaryButton(
                            "Continue with Google",
                            mark: GoogleMark.image,
                            isLoading: loadingProvider == .google,
                            isDisabled: (isBusy && loadingProvider != .google) || !model.isOnline
                        ) {
                            Task { await signIn(provider: .google) { try await model.env.auth.signInWithGoogle() } }
                        }

                        // A glass capsule like Google's, never bare text: the three ways in read as one set.
                        SecondaryButton("Continue with email", isDisabled: isBusy) {
                            bannerError = nil
                            emailError = nil
                            navigate(to: .email, advancing: true)
                        }
                    }

                    legalFooter
                        .padding(.top, Spacing.l)
                }
                .padding(.horizontal, Spacing.gutter)
                .padding(.top, wordsTop)
                .padding(.bottom, bottomSafe + Spacing.s)
                .frame(minHeight: screen.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollContentBackground(.hidden)
        }
        .ignoresSafeArea()
    }

    // MARK: - Step 2A: Email Entry

    private var emailStepView: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: Spacing.xl) {
                    VStack(alignment: .leading, spacing: Spacing.s) {
                        Text("Continue with email")
                            .textStyle(.screenTitle)
                            .foregroundStyle(Color.rm.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)

                        Text("Sign in to your account or create a new one.")
                            .textStyle(.callout)
                            .foregroundStyle(Color.rm.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .eclipseScrim(.radial)

                    if !model.isOnline {
                        offlineNotice
                    }

                    Field(
                        label: "Email address",
                        text: $email,
                        placeholder: "name@example.com",
                        error: emailError,
                        systemImage: "envelope",
                        isDisabled: isBusy,
                        keyboardType: .emailAddress,
                        textContentType: .emailAddress,
                        submitLabel: .continue,
                        onSubmit: proceedFromEmail
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .onChange(of: email) { _, _ in
                        if emailError != nil { emailError = nil }
                        if bannerError != nil { bannerError = nil }
                    }
                }
                .padding(.horizontal, Spacing.gutter)
                .padding(.top, Spacing.l)
                .padding(.bottom, Spacing.section)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)

            VStack(spacing: Spacing.m) {
                PrimaryButton("Continue", isDisabled: isBusy) {
                    proceedFromEmail()
                }
                legalFooter
            }
            .padding(.horizontal, Spacing.gutter)
            .padding(.top, Spacing.l)
            .padding(.bottom, Spacing.l)
            .background(alignment: .bottom) {
                EclipseScrim(placement: .bottom)
                    .ignoresSafeArea(edges: .bottom)
            }
        }
    }

    // MARK: - Step 2B: Password (Sign In + Create Account)

    private var passwordStepView: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: Spacing.xl) {
                    VStack(alignment: .leading, spacing: Spacing.s) {
                        Text(emailMode == .signIn ? "Enter your password" : "Create a password")
                            .textStyle(.screenTitle)
                            .foregroundStyle(Color.rm.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)

                        emailSummaryPill
                    }
                    .eclipseScrim(.radial)

                    emailModePicker

                    if !model.isOnline {
                        offlineNotice
                    }

                    if let bannerError {
                        errorNotice(bannerError)
                    }

                    VStack(alignment: .leading, spacing: Spacing.l) {
                        Field(
                            label: "Password",
                            text: $password,
                            placeholder: emailMode == .signIn ? "Your password" : "At least 8 characters",
                            helperText: emailMode == .createAccount ? "Use 8 to 128 characters." : nil,
                            error: passwordError,
                            systemImage: "lock",
                            isSecure: !showPassword,
                            isDisabled: isBusy,
                            textContentType: emailMode == .signIn ? .password : .newPassword,
                            submitLabel: emailMode == .signIn ? .go : .next,
                            onSubmit: {
                                if emailMode == .signIn {
                                    submitPassword()
                                }
                            }
                        )
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .onChange(of: password) { _, _ in
                            if passwordError != nil { passwordError = nil }
                            if bannerError != nil { bannerError = nil }
                        }

                        if emailMode == .createAccount {
                            Field(
                                label: "Confirm password",
                                text: $confirmPassword,
                                placeholder: "Re-enter password",
                                error: confirmPasswordError,
                                systemImage: "lock",
                                isSecure: !showPassword,
                                isDisabled: isBusy,
                                textContentType: .newPassword,
                                submitLabel: .go,
                                onSubmit: submitPassword
                            )
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                            .onChange(of: confirmPassword) { _, _ in
                                if confirmPasswordError != nil { confirmPasswordError = nil }
                                if bannerError != nil { bannerError = nil }
                            }
                        }

                        passwordUtilityRow
                    }
                }
                .padding(.horizontal, Spacing.gutter)
                .padding(.top, Spacing.l)
                .padding(.bottom, Spacing.section)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)

            VStack(spacing: Spacing.m) {
                PrimaryButton(
                    emailMode == .signIn ? "Sign in" : "Create account",
                    isLoading: loadingProvider == .email,
                    isDisabled: !model.isOnline
                ) {
                    submitPassword()
                }
                legalFooter
            }
            .padding(.horizontal, Spacing.gutter)
            .padding(.top, Spacing.l)
            .padding(.bottom, Spacing.l)
            .background(alignment: .bottom) {
                EclipseScrim(placement: .bottom)
                    .ignoresSafeArea(edges: .bottom)
            }
        }
    }

    // MARK: - Step 2C: Forgot Password

    private var forgotPasswordView: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: Spacing.xl) {
                    VStack(alignment: .leading, spacing: Spacing.s) {
                        Text("Reset your password")
                            .textStyle(.screenTitle)
                            .foregroundStyle(Color.rm.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)

                        Text("Enter the email address for your account.")
                            .textStyle(.callout)
                            .foregroundStyle(Color.rm.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .eclipseScrim(.radial)

                    Field(
                        label: "Email address",
                        text: $email,
                        placeholder: "name@example.com",
                        error: emailError,
                        systemImage: "envelope",
                        isDisabled: isBusy,
                        keyboardType: .emailAddress,
                        textContentType: .emailAddress,
                        submitLabel: .send,
                        onSubmit: submitPasswordReset
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .onChange(of: email) { _, _ in
                        if emailError != nil { emailError = nil }
                        if resetStatusMessage != nil { resetStatusMessage = nil }
                        if resetSentTo != nil { resetSentTo = nil }
                    }

                    if let resetStatusMessage {
                        errorNotice(resetStatusMessage)
                    }
                    if let resetSentTo {
                        Label("If there's an account for \(resetSentTo), a reset link is on its way. Check your email.",
                              systemImage: "checkmark.circle.fill")
                            .textStyle(.footnote)
                            .foregroundStyle(Color.rm.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .transition(.opacity)
                    }
                }
                .padding(.horizontal, Spacing.gutter)
                .padding(.top, Spacing.l)
                .padding(.bottom, Spacing.section)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)

            VStack(spacing: Spacing.m) {
                PrimaryButton(
                    "Send reset link",
                    isLoading: loadingProvider == .reset,
                    isDisabled: !model.isOnline
                ) {
                    submitPasswordReset()
                }
            }
            .padding(.horizontal, Spacing.gutter)
            .padding(.top, Spacing.l)
            .padding(.bottom, Spacing.l)
            .background(alignment: .bottom) {
                EclipseScrim(placement: .bottom)
                    .ignoresSafeArea(edges: .bottom)
            }
        }
    }

    // MARK: - Supporting Components

    private var emailSummaryPill: some View {
        let displayEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        return HStack(spacing: Spacing.s) {
            Text(displayEmail.isEmpty ? "No email entered" : displayEmail)
                .textStyle(.callout)
                .foregroundStyle(Color.rm.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)

            Button {
                navigateBack()
            } label: {
                Text("Change")
                    .textStyle(.footnote)
                    .foregroundStyle(Color.rm.textPrimary)
                    .underline()
                    .frame(minHeight: Metrics.minHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isBusy)
            .accessibilityLabel("Change email address")
        }
    }

    private var emailModePicker: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: Spacing.xs))
            : AnyLayout(HStackLayout(spacing: Spacing.xs))

        return layout {
            ForEach(EmailMode.allCases) { mode in
                let isSelected = emailMode == mode
                Button {
                    guard emailMode != mode else { return }
                    Haptics.shared.selection()
                    withAnimation(Motion.resolved(Motion.press, reduceMotion: reduceMotion)) {
                        emailMode = mode
                        passwordError = nil
                        confirmPasswordError = nil
                        bannerError = nil
                    }
                } label: {
                    Text(mode.rawValue)
                        .textStyle(.footnote)
                        .foregroundStyle(isSelected ? Color.rm.textPrimary : Color.rm.textSecondary)
                        .frame(maxWidth: .infinity, minHeight: Metrics.minHitTarget)
                        .padding(.horizontal, Spacing.m)
                        .background {
                            RoundedRectangle(
                                cornerRadius: Radius.concentric(outer: Radius.control, padding: Spacing.xs),
                                style: .continuous
                            )
                            .fill(isSelected ? Color.rm.lineStrong : .clear)
                        }
                }
                .buttonStyle(.plain)
                .disabled(isBusy)
                .accessibilityLabel(mode.rawValue)
                .accessibilityValue(isSelected ? "Selected" : "Not selected")
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(Spacing.xs)
        .glassSurface(cornerRadius: Radius.control)
    }

    @ViewBuilder
    private var passwordUtilityRow: some View {
        let toggleButton = Button {
            Haptics.shared.selection()
            showPassword.toggle()
        } label: {
            HStack(spacing: Spacing.xs) {
                Image(systemName: showPassword ? "eye.slash" : "eye")
                    .font(.footnote.weight(.medium))
                    .accessibilityHidden(true)
                Text(showPassword ? "Hide password" : "Show password")
                    .textStyle(.footnote)
            }
            .foregroundStyle(Color.rm.textSecondary)
            .frame(minHeight: Metrics.minHitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isBusy)

        let forgotButton = Button {
            bannerError = nil
            resetStatusMessage = nil
            emailError = nil
            navigate(to: .forgotPassword, advancing: true)
        } label: {
            Text("Forgot password")
                .textStyle(.footnote)
                .foregroundStyle(Color.rm.textSecondary)
                .frame(minHeight: Metrics.minHitTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isBusy)

        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                toggleButton
                if emailMode == .signIn {
                    forgotButton
                }
            }
        } else {
            HStack(spacing: Spacing.m) {
                toggleButton
                Spacer(minLength: Spacing.s)
                if emailMode == .signIn {
                    forgotButton
                }
            }
        }
    }

    private var offlineNotice: some View {
        GlassCard(
            padding: Spacing.m,
            edgeTint: Color.rm.amber
        ) {
            HStack(alignment: .top, spacing: Spacing.m) {
                Image(systemName: "wifi.slash")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Color.rm.amber)
                    .accessibilityHidden(true)

                Text("You're offline. Connect to the internet to sign in.")
                    .textStyle(.footnote)
                    .foregroundStyle(Color.rm.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func errorNotice(_ message: String) -> some View {
        GlassCard(
            padding: Spacing.m,
            edgeTint: Color.rm.amber
        ) {
            HStack(alignment: .top, spacing: Spacing.m) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Color.rm.amber)
                    .accessibilityHidden(true)

                Text(message)
                    .textStyle(.footnote)
                    .foregroundStyle(Color.rm.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .transition(.opacity)
        .accessibilityElement(children: .combine)
    }

    private var legalFooter: some View {
        HStack(spacing: Spacing.m) {
            Button {
                presentedLegal = .terms
            } label: {
                Text("Terms")
                    .textStyle(.footnote)
                    .foregroundStyle(Color.rm.textSecondary)
                    .underline()
                    .frame(minWidth: Metrics.minHitTarget, minHeight: Metrics.minHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Terms of Service")

            Text("·")
                .textStyle(.footnote)
                .foregroundStyle(Color.rm.textTertiary)
                .accessibilityHidden(true)

            Button {
                presentedLegal = .privacy
            } label: {
                Text("Privacy")
                    .textStyle(.footnote)
                    .foregroundStyle(Color.rm.textSecondary)
                    .underline()
                    .frame(minWidth: Metrics.minHitTarget, minHeight: Metrics.minHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Privacy Policy")
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Actions & Validation

    private func navigate(to destination: Step, advancing: Bool) {
        Haptics.shared.selection()
        isAdvancing = advancing
        withAnimation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion)) {
            step = destination
        }
    }

    private func navigateBack() {
        bannerError = nil
        switch step {
        case .providers:
            break
        case .email:
            navigate(to: .providers, advancing: false)
        case .password:
            passwordError = nil
            confirmPasswordError = nil
            navigate(to: .email, advancing: false)
        case .forgotPassword:
            resetStatusMessage = nil
            navigate(to: .password, advancing: false)
        }
    }

    private func validateEmailInput() -> String? {
        do {
            guard let normalized = try Validation.email(email) else {
                emailError = "Enter your email address."
                Haptics.shared.error()
                return nil
            }
            email = normalized
            emailError = nil
            return normalized
        } catch {
            emailError = error.message
            Haptics.shared.error()
            return nil
        }
    }

    private func proceedFromEmail() {
        guard validateEmailInput() != nil else { return }
        passwordError = nil
        confirmPasswordError = nil
        bannerError = nil
        navigate(to: .password, advancing: true)
    }

    private func submitPassword() {
        guard let normalizedEmail = validateEmailInput() else {
            navigate(to: .email, advancing: false)
            return
        }

        switch emailMode {
        case .signIn:
            guard !password.isEmpty else {
                passwordError = "Enter your password."
                Haptics.shared.error()
                return
            }
            passwordError = nil
            Task {
                await signIn(provider: .email) {
                    try await model.env.auth.signIn(email: normalizedEmail, password: password)
                }
            }

        case .createAccount:
            do {
                let validPassword = try Validation.password(password)
                passwordError = nil
                guard confirmPassword == validPassword else {
                    confirmPasswordError = "Passwords don't match. Enter the same password twice."
                    Haptics.shared.error()
                    return
                }
                confirmPasswordError = nil
                Task {
                    await signIn(provider: .email) {
                        try await model.env.auth.signUp(email: normalizedEmail, password: validPassword)
                    }
                }
            } catch {
                passwordError = error.message
                Haptics.shared.error()
            }
        }
    }

    private func submitPasswordReset() {
        guard let address = validateEmailInput(), !isSendingReset else { return }
        isSendingReset = true
        Task {
            defer { isSendingReset = false }
            do {
                try await model.env.auth.sendPasswordReset(email: address)
                Haptics.shared.cancelled()
                withAnimation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion)) {
                    resetStatusMessage = nil
                    resetSentTo = address
                }
            } catch {
                guard let message = AuthErrorMapper.message(for: error) else { return }
                Haptics.shared.error()
                withAnimation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion)) {
                    resetSentTo = nil
                    resetStatusMessage = message
                }
            }
        }
    }

    private func signIn(provider: ActiveProvider, operation: () async throws -> Void) async {
        guard !isBusy else { return }
        bannerError = nil
        loadingProvider = provider
        defer { loadingProvider = nil }

        do {
            try await operation()
            Haptics.shared.cancelled()
        } catch {
            if let message = AuthErrorMapper.message(for: error) {
                Haptics.shared.error()
                withAnimation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion)) {
                    bannerError = message
                }
            }
        }
    }

    // MARK: - Launch Arguments

    private static func launchState() -> (step: Step?, mode: EmailMode?) {
        let arguments = ProcessInfo.processInfo.arguments
        #if !DEBUG
        guard arguments.contains("-demo") else { return (nil, nil) }
        #endif
        guard let index = arguments.firstIndex(of: "-signin-step"),
              arguments.indices.contains(index + 1) else {
            return (nil, nil)
        }
        switch arguments[index + 1].lowercased() {
        case "providers": return (.providers, .signIn)
        case "email": return (.email, .signIn)
        case "password": return (.password, .signIn)
        case "create": return (.password, .createAccount)
        case "forgot": return (.forgotPassword, .signIn)
        default: return (nil, nil)
        }
    }
}

// MARK: - Terms & Privacy Sheet

private struct LegalSection: Identifiable {
    let id = UUID()
    let heading: String
    let body: String
}

private enum LegalCopy {
    static let terms: [LegalSection] = [
        LegalSection(
            heading: "How RescueMate helps",
            body: "RescueMate lets you alert your chosen contacts and share your location and medical details during an emergency. It works alongside, and does not replace, local emergency services."
        ),
        LegalSection(
            heading: "Your responsibility",
            body: "Keep your circle's phone numbers and your medical details up to date. RescueMate depends on your iPhone having power, permissions, and a network connection to reach your contacts."
        ),
        LegalSection(
            heading: "Your account",
            body: "You can sign out or delete your account and saved details at any time from the You tab."
        ),
    ]

    static let privacy: [LegalSection] = [
        LegalSection(
            heading: "What is saved",
            body: "Your profile, medical details, and emergency contacts are saved on this iPhone so RescueMate can act quickly even when your connection is poor, and backed up to your RescueMate account (Google Firebase) so they return when you sign in again. Turning off medical sharing keeps them backed up; alerts just leave them out."
        ),
        LegalSection(
            heading: "When details are shared",
            body: "When an alert goes out, your name, what happened, and your location go to the people in your circle by text and phone call (sent through Twilio), and to their RescueMate app if you linked them. Medical details you choose to share are read out in the call and shown in a linked person's app while you need help, never in a text. Ended alerts are deleted after 30 days."
        ),
        LegalSection(
            heading: "Permissions",
            body: "RescueMate asks for location, notifications, motion, microphone, and Bluetooth only when you tap Allow. The camera is used only when you scan a RescueMate code. You can change any permission later in Settings. The online voice assistant sends what you say to ElevenLabs while it is open."
        ),
    ]
}

private struct LegalSummarySheet: View {
    @Environment(\.dismiss) private var dismiss

    let title: String
    let sections: [LegalSection]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.l) {
                    ForEach(sections) { section in
                        GlassCard {
                            VStack(alignment: .leading, spacing: Spacing.s) {
                                Text(section.heading)
                                    .textStyle(.headline)
                                    .foregroundStyle(Color.rm.textPrimary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(section.body)
                                    .textStyle(.callout)
                                    .foregroundStyle(Color.rm.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                .padding(.horizontal, Spacing.gutter)
                .padding(.vertical, Spacing.l)
            }
            .background(Color.rm.void)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(Color.rm.textPrimary)
                }
            }
        }
    }
}

// MARK: - Previews

#Preview("Sign in · Providers") {
    SignInView(initialStep: .providers)
        .previewApp(.signin)
}

#Preview("Sign in · Email") {
    SignInView(initialStep: .email)
        .previewApp(.signin)
}

#Preview("Sign in · Password") {
    SignInView(initialStep: .password, initialEmailMode: .signIn)
        .previewApp(.signin)
}

#Preview("Sign in · Create account") {
    SignInView(initialStep: .password, initialEmailMode: .createAccount)
        .previewApp(.signin)
}

#Preview("Sign in · AX3") {
    SignInView(initialStep: .providers)
        .previewApp(.signin)
        .environment(\.dynamicTypeSize, .accessibility3)
}

/// Google's "G", taken from the GoogleSignIn package's own resources (its sign-in branding asks for the mark);
/// nil, and the button shows its words alone, if the bundle is ever missing.
private enum GoogleMark {
    static let image: Image? = Bundle.main
        .url(forResource: "GoogleSignIn_GoogleSignIn", withExtension: "bundle")
        .flatMap(Bundle.init(url:))
        .flatMap { UIImage(named: "google", in: $0, with: nil) }
        .map { Image(uiImage: $0) }
}
