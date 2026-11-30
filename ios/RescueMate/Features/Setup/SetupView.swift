import RescueMateCore
import SwiftUI

/// Four-step guided setup over the ambient Eclipse, ending as the Eclipse morphs into Guard's orb on
/// "You're protected", or into its amber orb on "Almost there" with the first thing to fix as a readiness
/// banner and the button that fixes it while Guard would still need attention; "Start using RescueMate"
/// hands off to the main tabs (DESIGN.md §7.3).
struct SetupView: View {
    enum Step: Int, CaseIterable, Equatable {
        case you = 0
        case medical = 1
        case circle = 2
        case permissions = 3
        case complete = 4

        var number: Int { rawValue + 1 }

        var title: String {
            switch self {
            case .you: "About you"
            case .medical: "Medical details"
            case .circle: "Your circle"
            case .permissions: "Permissions"
            case .complete: "You're protected"
            }
        }

        static let totalFormSteps = 4
    }

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    @State private var step: Step
    @State private var isAdvancing = true
    @State private var hasHydrated = false
    /// The saved details the draft was last filled from (`SetupDraft` says how untouched fields follow them).
    @State private var hydrated: SetupDraft?

    // Step 1: You
    @State private var fullName = ""
    @State private var birthDate: BirthDate?
    @State private var bloodType: BloodType?
    @State private var nameError: String?
    @State private var birthDateError: String?

    // Step 2: Medical details
    @State private var conditionOptions: [String] = MedicalOptions.conditions
    @State private var selectedConditions: Set<String> = []
    @State private var allergyOptions: [String] = MedicalOptions.allergies
    @State private var selectedAllergies: Set<String> = []
    @State private var medicationOptions: [String] = MedicalOptions.medications
    @State private var selectedMedications: Set<String> = []
    @State private var sharesMedicalDetails = true

    // Step 3: Your circle
    @State private var requestAddContactSheet = false

    // Step 4: Permissions
    @State private var permissionStatuses: [Permission: PermissionStatus] = [:]

    // Completion moment
    @State private var hasRevealedComplete = false
    @State private var isFixing = false

    init(initialStep: Step? = nil) {
        _step = State(initialValue: initialStep ?? Self.launchStep() ?? .you)
    }

    private var eclipseState: EclipseState {
        // At accessibility sizes the finish stacks from the top on the calm sky, so no text sits on a ring.
        // Otherwise it is Guard's orb in Guard's colour: amber while something is still open.
        guard step == .complete, !dynamicTypeSize.isAccessibilitySize else { return .ambient }
        return isMomentProtected ? .guarding(heartRate: nil) : .attention(heartRate: nil)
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

    var body: some View {
        ZStack {
            if step == .complete {
                protectedMomentView
                    .transition(.opacity)
            } else {
                wizardView
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .eclipse(eclipseState)
        .animation(Motion.resolved(Motion.morph, reduceMotion: reduceMotion), value: step == .complete)
        .onAppear {
            hydrateFromModelIfNeeded()
        }
        .onChange(of: model.data.cloudRecord) { _, _ in
            adoptSavedDetails()
        }
        .task {
            await refreshPermissionStatuses()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await refreshPermissionStatuses() }
            } else if phase == .background || phase == .inactive {
                persistInProgressDraft()
            }
        }
    }

    // MARK: - Wizard Layout (Steps 1–4)

    private var wizardView: some View {
        VStack(spacing: 0) {
            progressHeader

            ScrollView(.vertical, showsIndicators: false) {
                ZStack(alignment: .topLeading) {
                    switch step {
                    case .you:
                        SetupYouStep(
                            fullName: $fullName,
                            birthDate: $birthDate,
                            bloodType: $bloodType,
                            nameError: $nameError,
                            birthDateError: $birthDateError
                        )
                        .transition(stepTransition)

                    case .medical:
                        SetupMedicalStep(
                            conditionOptions: $conditionOptions,
                            selectedConditions: $selectedConditions,
                            allergyOptions: $allergyOptions,
                            selectedAllergies: $selectedAllergies,
                            medicationOptions: $medicationOptions,
                            selectedMedications: $selectedMedications,
                            sharesMedicalDetails: $sharesMedicalDetails
                        )
                        .onChange(of: selectedConditions) { _, _ in persistMedical() }
                        .onChange(of: selectedAllergies) { _, _ in persistMedical() }
                        .onChange(of: selectedMedications) { _, _ in persistMedical() }
                        .onChange(of: sharesMedicalDetails) { _, _ in persistMedical() }
                        .transition(stepTransition)

                    case .circle:
                        SetupCircleStep(isShowingAddSheet: $requestAddContactSheet)
                            .transition(stepTransition)

                    case .permissions:
                        SetupPermissionsStep(statuses: $permissionStatuses)
                            .transition(stepTransition)

                    case .complete:
                        EmptyView()
                    }
                }
                .padding(.horizontal, Spacing.gutter)
                .padding(.top, Spacing.l)
                .padding(.bottom, Spacing.section)
                .animation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion), value: step)
            }
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .pinnedBottomBar {
                bottomBar
            }
        }
    }

    // MARK: - Top Progress Header

    private var progressHeader: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            HStack(spacing: Spacing.m) {
                if step != .you {
                    Button {
                        goBack()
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
                    .accessibilityLabel("Back")
                    .accessibilityHint("Returns to the previous setup step")
                } else {
                    Wordmark()
                        .frame(minHeight: Metrics.minHitTarget)
                }

                Spacer(minLength: Spacing.s)

                // One string, so the tracking is even: "STEP 2 OF 4".
                Text("Step \(step.number) of \(Step.totalFormSteps)")
                    .textStyle(.telemetry)
                    .foregroundStyle(Color.rm.textTertiary)
                    .contentTransition(.numericText())
                    .accessibilityLabel("Step \(step.number) of \(Step.totalFormSteps)")
            }

            progressTicks
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Setup progress")
                .accessibilityValue("Step \(step.number) of \(Step.totalFormSteps), \(step.title)")
        }
        .padding(.horizontal, Spacing.gutter)
        .padding(.top, Spacing.m)
        .padding(.bottom, Spacing.m)
        .background(alignment: .top) {
            EclipseScrim(placement: .top)
                .frame(height: Metrics.scrimEdgeHeight)
                .ignoresSafeArea(edges: .top)
        }
    }

    /// Progress as a fine ticked line, like the Eclipse's rim: one run of ticks per step, the first of each
    /// run long, lit as far as the person has come. A step's ticks light one after another as it is reached
    /// and go out the same way when the person steps back.
    private var progressTicks: some View {
        let ticksPerStep = Metrics.sosTickCount / Step.totalFormSteps

        return HStack(alignment: .bottom, spacing: Spacing.s) {
            ForEach(0..<Step.totalFormSteps, id: \.self) { segment in
                let isLit = segment <= step.rawValue
                let tickOpacity = isLit ? Metrics.tickActiveOpacity : Metrics.tickIdleOpacity
                HStack(alignment: .bottom, spacing: 0) {
                    ForEach(0..<ticksPerStep, id: \.self) { tick in
                        Capsule(style: .continuous)
                            .fill(Color.rm.textPrimary.opacity(tickOpacity))
                            .frame(
                                width: Stroke.tick,
                                height: tick == 0 ? Metrics.sosTickActiveLength : Metrics.sosTickLength
                            )
                            .frame(maxWidth: .infinity)
                            .animation(
                                Motion.resolved(
                                    Motion.fluid.delay(Double(tick) * Motion.staggerDelay),
                                    reduceMotion: reduceMotion
                                ),
                                value: isLit
                            )
                    }
                }
            }
        }
        .frame(height: Metrics.sosTickActiveLength, alignment: .bottom)
    }

    // MARK: - Pinned Bottom Action

    /// The action sits on a fade to black, not in a glass tray (DESIGN.md §6): content scrolling beneath
    /// it fades out instead of showing through, and the `safeAreaInset` lets the last row scroll clear.
    private var bottomBar: some View {
        VStack(spacing: Spacing.s) {
            switch step {
            case .you:
                PrimaryButton("Continue") {
                    advanceFromYou()
                }

            case .medical:
                PrimaryButton("Continue") {
                    persistMedical()
                    goForward(to: .circle)
                }

            case .circle:
                if model.data.contacts.isEmpty {
                    PrimaryButton("Add a contact", systemImage: "person.badge.plus") {
                        requestAddContactSheet = true
                    }
                    QuietButton("Skip for now") {
                        goForward(to: .permissions)
                    }
                } else {
                    PrimaryButton("Continue") {
                        goForward(to: .permissions)
                    }
                }

            case .permissions:
                PrimaryButton("Finish setup") {
                    enterProtectedMoment()
                }

            case .complete:
                EmptyView()
            }
        }
        .padding(.horizontal, Spacing.gutter)
        .padding(.top, Spacing.xl)
        .padding(.bottom, Spacing.s)
        .frame(maxWidth: .infinity)
    }

    // MARK: - Finish Moment

    private var protectedMomentView: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                accessibleProtectedMoment
            } else {
                orbProtectedMoment
            }
        }
        .task {
            withAnimation(Motion.resolved(Motion.settle, reduceMotion: reduceMotion)) {
                hasRevealedComplete = true
            }
        }
    }

    /// Same rule as Guard's status: "You're protected" only when nothing is open.
    private var isMomentProtected: Bool { !model.needsAttention }
    private var isMomentRevealed: Bool { hasRevealedComplete || reduceMotion }

    /// Laid out from Guard's orb: the pill sits inside the dark disc, the words start clearly below the orb's
    /// lower rim, and the action rests at the bottom. The outer reader keeps the real safe-area insets; the
    /// inner one fills the screen, so its size is the Eclipse's own.
    private var orbProtectedMoment: some View {
        GeometryReader { safe in
            let insets = safe.safeAreaInsets
            orbMomentLayout(bottomSafe: insets.bottom)
        }
    }

    private func orbMomentLayout(bottomSafe: CGFloat) -> some View {
        let isRevealed = isMomentRevealed

        return GeometryReader { screen in
            let orbCenter = EclipseGeometry.guardOrbCenter(in: screen.size)
            let wordsTop = orbCenter.y + EclipseGeometry.guardOrbDiameter(in: screen.size) / 2 + Spacing.section

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    momentWords
                        .frame(maxWidth: .infinity)
                        .padding(.top, wordsTop)
                        .opacity(isRevealed ? 1 : 0)
                        .offset(y: isRevealed ? 0 : Motion.staggerRise)

                    Spacer(minLength: Spacing.section)

                    momentActions
                        .padding(.bottom, bottomSafe + Spacing.l)
                }
                .animation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion), value: isMomentProtected)
                .padding(.horizontal, Spacing.gutter)
                .frame(minHeight: screen.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .overlay(alignment: .topLeading) {
                momentPill
                    .opacity(isRevealed ? 1 : 0)
                    .position(orbCenter)
            }
        }
        .ignoresSafeArea()
    }

    /// AX1–AX5 on the calm sky: the status, the words and the skip stack from under the status bar, with only
    /// the one primary action pinned (at these sizes a pinned pair crowds the viewport).
    private var accessibleProtectedMoment: some View {
        let isRevealed = isMomentRevealed

        return ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: Spacing.l) {
                momentPill
                momentWords
                momentSkip
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, Spacing.gutter)
            .padding(.top, Spacing.l)
            .padding(.bottom, Spacing.l)
            .opacity(isRevealed ? 1 : 0)
            .offset(y: isRevealed ? 0 : Motion.staggerRise)
            .animation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion), value: isMomentProtected)
        }
        .scrollBounceBehavior(.basedOnSize)
        .pinnedBottomBar {
            momentPrimary
                .padding(.horizontal, Spacing.gutter)
                .padding(.top, Spacing.m)
                .padding(.bottom, Spacing.l)
        }
    }

    @ViewBuilder private var momentPill: some View {
        if isMomentProtected {
            StatusPill.protected
        } else {
            StatusPill.needsAttention
        }
    }

    private var momentWords: some View {
        let isProtected = isMomentProtected
        let firstName = model.data.contacts.first.map { EmergencyHelpers.firstName(of: $0.name) }

        return VStack(spacing: Spacing.l) {
            Text(isProtected ? "You're protected" : "Almost there")
                .textStyle(.screenTitle)
                .foregroundStyle(Color.rm.textPrimary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            if !isProtected, let item = openItem {
                // Guard's needs-attention banner: what is open, and what to do about it. The button below
                // fixes it.
                ReadinessRow(title: item.title, detail: firstThingToFix(firstName: firstName))
                    .transition(.opacity)
            } else {
                Text(isProtected ? protectedLine(firstName: firstName) : firstThingToFix(firstName: firstName))
                .textStyle(.body)
                .foregroundStyle(Color.rm.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var momentActions: some View {
        VStack(spacing: Spacing.s) {
            momentPrimary
            momentSkip
        }
    }

    /// The one primary action: the fix for what is still open, else starting.
    @ViewBuilder private var momentPrimary: some View {
        if !isMomentProtected, let item = openItem, let fix = item.fix {
            PrimaryButton(fixLabel(for: item), isLoading: isFixing) {
                performFix(fix)
            }
        } else {
            PrimaryButton("Start using RescueMate") {
                startUsing()
            }
        }
    }

    /// The way past an open item; it says what the person goes on without.
    @ViewBuilder private var momentSkip: some View {
        if !isMomentProtected, let item = openItem, item.fix != nil {
            QuietButton(skipLabel(for: item)) {
                startUsing()
            }
        }
    }

    /// The honest skip: it names what is still off.
    private func skipLabel(for item: ReadinessItem) -> String {
        // At accessibility sizes a short form that stays on one line, so the skip is never read as "Continue".
        if dynamicTypeSize.isAccessibilitySize {
            switch item.id {
            case .location: return "Skip location"
            case .notifications: return "Skip notifications"
            case .motion: return "Skip fall detection"
            case .sensor: return "Skip the sensor"
            case .noContacts: return model.data.contacts.isEmpty ? "Skip the circle" : "Skip for now"
            case .offline: return "Go on offline"
            }
        }
        return switch item.id {
        case .location: "Continue without location"
        case .notifications: "Continue without notifications"
        case .motion: "Continue without fall detection"
        case .sensor: "Continue without the sensor"
        // With a circle, this item is a saved number the backend can't use.
        case .noContacts: model.data.contacts.isEmpty ? "Continue without a circle" : "Continue without fixing it"
        case .offline: "Continue offline"
        }
    }

    /// The open item setup names and offers to fix: the first one this iPhone can fix, else the first.
    private var openItem: ReadinessItem? {
        model.readiness.first { $0.fix != nil } ?? model.readiness.first
    }

    /// The fix button says what it turns on, where Guard's row beside its title can just say "Turn on".
    private func fixLabel(for item: ReadinessItem) -> String {
        switch item.id {
        case .noContacts: "Add a contact"
        case .offline: "Connect"
        case .location:
            model.permissions[.location] == .granted ? "Turn on precise location" : "Turn on location"
        case .notifications: "Turn on notifications"
        case .motion: "Turn on Motion & Fitness"
        case .sensor: item.fix == .connectSensor ? "Reconnect your sensor" : "Turn on Bluetooth"
        }
    }

    /// Guard's fix for the same item. Once it lands the screen reads "You're protected"; adding a contact
    /// or pairing a sensor happens in the app's tabs, so those end setup there.
    private func performFix(_ fix: ReadinessItem.Fix) {
        guard !isFixing else { return }
        isFixing = true
        Task {
            await model.performReadinessFix(fix, openURL: openURL)
            isFixing = false
            if fix == .addContact || fix == .connectSensor {
                model.completeSetup()
            }
        }
    }

    private func startUsing() {
        Haptics.shared.selection()
        model.completeSetup()
    }

    /// The open item, said as what to do and what it gives the person.
    /// Who is called first, and, when fall detection is on, its one limit: the promise this screen sets.
    private func protectedLine(firstName: String?) -> String {
        let call = firstName.map { "We'll call \($0) first if you need help." }
        let falls = model.data.settings.isFallDetectionOn ? "Falls are noticed while RescueMate is open." : nil
        return [call, falls].compactMap { $0 }.joined(separator: " ")
    }

    private func firstThingToFix(firstName: String?) -> String {
        let circle = firstName ?? "your circle"
        guard let item = openItem else {
            // Only a saved-details problem is open; Guard shows it in full.
            return "Your saved details need attention. You'll see what to do on the next screen."
        }
        switch item.id {
        case .noContacts:
            return "Add someone to your circle so RescueMate can alert them."
        case .offline:
            return model.isOnline
                ? "Your details will back up when your account can be reached."
                : "Connect to the internet so alerts can reach \(circle)."
        case .location:
            return model.permissions[.location] == .granted
                ? "Turn on precise location so \(circle) can find you."
                : "Turn on location so \(circle) can find you."
        case .notifications:
            return "Turn on notifications so you're warned before \(circle) is alerted."
        case .motion:
            return item.fix == nil
                ? "Fall detection can't run on this iPhone. SOS still works."
                : "Turn on Motion & Fitness so a fall can be noticed."
        case .sensor:
            if case .none = model.sensor {
                return "Pair a heart-rate sensor so an unusual heart rate can be noticed."
            }
            // The banner names it above this line.
            return item.detail
        }
    }

    // MARK: - Step Transitions & Persistence

    private func advanceFromYou() {
        let validatedName: String
        do {
            validatedName = try Validation.name(fullName)
            nameError = nil
        } catch {
            nameError = error.message
            Haptics.shared.error()
            return
        }

        var validatedBirthDate: BirthDate?
        if let birthDate {
            do {
                let today = SetupYouStep.birthDate(from: model.env.clock.now())
                validatedBirthDate = try Validation.dateOfBirth(birthDate, today: today)
                birthDateError = nil
            } catch {
                birthDateError = error.message
                Haptics.shared.error()
                return
            }
        } else {
            birthDateError = nil
        }

        fullName = validatedName
        persistYou(name: validatedName, birthDate: validatedBirthDate, bloodType: bloodType)
        goForward(to: .medical)
    }

    private func goForward(to destination: Step) {
        Haptics.shared.selection()
        isAdvancing = true
        withAnimation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion)) {
            step = destination
        }
    }

    private func goBack() {
        persistInProgressDraft()
        Haptics.shared.selection()
        isAdvancing = false
        withAnimation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion)) {
            switch step {
            case .you, .complete: break
            case .medical: step = .you
            case .circle: step = .medical
            case .permissions: step = .circle
            }
        }
    }

    private func enterProtectedMoment() {
        persistInProgressDraft()
        Haptics.shared.cancelled()
        hasRevealedComplete = false
        withAnimation(Motion.resolved(Motion.morph, reduceMotion: reduceMotion)) {
            step = .complete
        }
    }

    private var draft: SetupDraft {
        get {
            SetupDraft(name: fullName, birthDate: birthDate, bloodType: bloodType, conditions: selectedConditions,
                       allergies: selectedAllergies, medications: selectedMedications)
        }
        nonmutating set {
            fullName = newValue.name
            birthDate = newValue.birthDate
            bloodType = newValue.bloodType
            selectedConditions = newValue.conditions
            selectedAllergies = newValue.allergies
            selectedMedications = newValue.medications
            conditionOptions = Self.prioritizedOptions(base: MedicalOptions.conditions, selected: selectedConditions)
            allergyOptions = Self.prioritizedOptions(base: MedicalOptions.allergies, selected: selectedAllergies)
            medicationOptions = Self.prioritizedOptions(base: MedicalOptions.medications, selected: selectedMedications)
        }
    }

    private var savedDraft: SetupDraft {
        let snapshot = model.data
        var name = snapshot.user?.name ?? ""
        if name.isEmpty, case .signedIn(let authUser) = model.session, let authName = authUser.name { name = authName }
        return SetupDraft(name: name, birthDate: snapshot.user?.dateOfBirth ?? snapshot.medical.dateOfBirth,
                          bloodType: snapshot.medical.bloodType, conditions: Set(snapshot.medical.conditions),
                          allergies: Set(snapshot.medical.allergies),
                          medications: Set(snapshot.medical.medications.map(\.name)))
    }

    private func hydrateFromModelIfNeeded() {
        guard !hasHydrated else { return }
        hasHydrated = true
        let saved = savedDraft
        draft = saved
        hydrated = saved
        sharesMedicalDetails = model.data.settings.sharesMedicalDetails
        permissionStatuses = model.permissions
    }

    /// Saved details changed under the wizard (the first sign-in's restore finished): fields the person has
    /// not touched take them; their own edits stay.
    private func adoptSavedDetails() {
        guard hasHydrated else { return }
        let saved = savedDraft
        let next = draft.adopting(saved, since: hydrated)
        if next != draft { draft = next }
        hydrated = saved
    }

    /// Writes only what the person changed: untouched fields would put the draft's first, possibly stale,
    /// values over details restored since.
    private func persistInProgressDraft() {
        let trimmedName = fullName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty, draft.changesYou(since: hydrated) {
            persistYou(name: trimmedName, birthDate: birthDate, bloodType: bloodType)
        }
        if draft.changesMedical(since: hydrated) { persistMedical() }
    }

    private func persistYou(name: String, birthDate: BirthDate?, bloodType: BloodType?) {
        model.update { snapshot in
            var profile = snapshot.user ?? UserProfile(name: name)
            profile.name = name
            profile.dateOfBirth = birthDate
            profile.updatedAt = model.env.clock.now()
            snapshot.user = profile

            if case .signedIn(let authUser) = model.session, snapshot.medical.userID.isEmpty {
                snapshot.medical.userID = authUser.id
            }
            snapshot.medical.dateOfBirth = birthDate
            snapshot.medical.bloodType = bloodType
        }
    }

    private func persistMedical() {
        model.update { snapshot in
            if case .signedIn(let authUser) = model.session, snapshot.medical.userID.isEmpty {
                snapshot.medical.userID = authUser.id
            }
            snapshot.medical.conditions = selectedConditions.sorted()
            snapshot.medical.allergies = selectedAllergies.sorted()

            let existingByName = Dictionary(
                snapshot.medical.medications.map { ($0.name, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            snapshot.medical.medications = selectedMedications.sorted().map { name in
                existingByName[name] ?? Medication(name: name)
            }
            snapshot.settings.sharesMedicalDetails = sharesMedicalDetails
        }
    }

    private func refreshPermissionStatuses() async {
        var latest = permissionStatuses
        for item in SetupPermissionItem.all {
            latest[item.permission] = await model.env.permissions.status(of: item.permission)
        }
        permissionStatuses = latest
    }

    /// Surfaces already-selected items at the top of a large catalog so they remain immediately visible.
    private static func prioritizedOptions(base: [String], selected: Set<String>) -> [String] {
        let selectedSorted = selected.sorted()
        let selectedLower = Set(selectedSorted.map { $0.lowercased() })
        let rest = base.filter { !selectedLower.contains($0.lowercased()) }
        return selectedSorted + rest
    }

    // MARK: - Launch Arguments

    private static func launchStep() -> Step? {
        let arguments = ProcessInfo.processInfo.arguments
        #if !DEBUG
        guard arguments.contains("-demo") else { return nil }
        #endif
        guard let index = arguments.firstIndex(of: "-setup-step"),
              arguments.indices.contains(index + 1) else {
            return nil
        }
        switch arguments[index + 1].lowercased() {
        case "1", "you": return .you
        case "2", "medical": return .medical
        case "3", "circle": return .circle
        case "4", "permissions": return .permissions
        case "5", "done", "protected": return .complete
        default: return nil
        }
    }
}

// MARK: - Previews

#Preview("Setup · 1 You") {
    SetupView(initialStep: .you)
        .previewApp(.setup)
}

#Preview("Setup · 2 Medical") {
    SetupView(initialStep: .medical)
        .previewApp(.setup)
}

#Preview("Setup · 3 Circle") {
    SetupView(initialStep: .circle)
        .previewApp(.setup)
}

#Preview("Setup · 4 Permissions") {
    SetupView(initialStep: .permissions)
        .previewApp(.setup)
}

#Preview("Setup · 4 Permissions (Denied)") {
    SetupView(initialStep: .permissions)
        .previewApp(.guardAttention)
}

#Preview("Setup · Protected") {
    SetupView(initialStep: .complete)
        .previewApp(.setup)
}

#Preview("Setup · Almost there") {
    SetupView(initialStep: .complete)
        .previewApp(.guardAttention)
}

#Preview("Setup · AX3") {
    SetupView(initialStep: .you)
        .previewApp(.setup)
        .environment(\.dynamicTypeSize, .accessibility3)
}
