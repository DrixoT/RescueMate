import RescueMateCore
import SwiftUI
import UIKit

/// Phase 2 active alerting and its resolved marked-safe state (DESIGN.md §7.6).
/// Shows live per-contact delivery status, the shared location, direct fallback call/text
/// actions whenever the backend has not confirmed or has refused, dialing the local emergency
/// number, and marking safe to tell the circle.
struct AlertingView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var placeName: String?
    @State private var reachedContactIDs: Set<String> = []
    @State private var messageDraft: MessageDraft?
    @State private var messageFallbackNote: String?
    @State private var hasAnnouncedAlerting = false

    private var eclipseState: EclipseState {
        switch model.emergency.state {
        case .alerting:
            // At accessibility sizes the cap would take the top of a viewport the words need: the calm sky,
            // as the countdown does.
            return dynamicTypeSize.isAccessibilitySize ? .ambient : .alerting
        case .resolved:
            // At accessibility sizes the marked-safe words stack from the top, so no ring sits behind them.
            if dynamicTypeSize.isAccessibilitySize { return .ambient }
            return (delivery ?? .sending).resolvedEclipse(
                anyTextFailed: allClearReceipts.contains { if case .failed = $0.state { true } else { false } }
            )
        case .countdown(let event, let deadline, _):
            return .countdown(start: event.triggeredAt, deadline: deadline)
        case .idle:
            return model.data.settings.isProtectionOn
                ? .guarding(heartRate: model.emergency.heartRate.map { Double($0.bpm) })
                : .paused
        }
    }

    private var isResolved: Bool {
        if case .resolved = model.emergency.state { return true }
        return false
    }

    private var activeLocation: Coordinate? {
        if let live = model.location, live.isValidLocation {
            return live
        }
        if let eventLoc = model.emergency.state.event?.location, eventLoc.isValidLocation {
            return eventLoc
        }
        return nil
    }

    var body: some View {
        ZStack {
            switch model.emergency.state {
            case .alerting(let event, let attempts, let since, let remote):
                activeAlertingView(event: event, attempts: attempts, since: since, remote: remote)
                    .transition(.handOff(reduceMotion: reduceMotion))
            case .resolved(_, .markedSafe, _, _):
                markedSafeView
                    .transition(.handOff(reduceMotion: reduceMotion))
            default:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .eclipse(eclipseState)
        .animation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion), value: isResolved)
        .task(id: displayedLocation) {
            await resolveLocationName()
        }
        .sheet(item: $messageDraft) { draft in
            MessageComposerSheet(recipients: draft.recipients, body: draft.body) {
                messageDraft = nil
            }
            .ignoresSafeArea()
        }
    }

    // MARK: - Active Alerting

    private func activeAlertingView(
        event: EmergencyEvent,
        attempts: [ContactAttempt],
        since: Date,
        remote: RemoteStatus
    ) -> some View {
        let hasNobodyToAlert = model.emergency.state.hasNobodyToAlert
        let needsDirectFallback = model.emergency.state.canFallBackToDirectCall

        return GeometryReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: Spacing.xl) {
                    headerSection(
                        event: event,
                        since: since,
                        remote: remote,
                        hasNobodyToAlert: hasNobodyToAlert,
                        needsDirectFallback: needsDirectFallback,
                        responder: firstResponder(attempts),
                        attempts: attempts
                    )

                    if needsDirectFallback {
                        directFallbackCard(event: event, remote: remote)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                    }

                    if !hasNobodyToAlert {
                        contactsSection(attempts: attempts)
                        // At accessibility sizes the lede follows the list, so the first contact's state is in
                        // view on arrival; the rows already say who is being called and texted.
                        if isLargeText {
                            lede(event: event, remote: remote, hasNobodyToAlert: hasNobodyToAlert,
                                 responder: model.emergency.state.automatedAlertsFailed ? nil : firstResponder(attempts),
                                 attempts: attempts)
                        }
                        locationCard(remote: remote)
                    }
                }
                .padding(.horizontal, Spacing.gutter)
                .padding(.top, EmergencyHelpers.alertingContentTop(in: proxy, compact: dynamicTypeSize.isAccessibilitySize))
                .padding(.bottom, Spacing.section)
                .animation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion), value: needsDirectFallback)
            }
            .scrollContentBackground(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .fadesBelowAlertingRim(contentTop: EmergencyHelpers.alertingContentTop(in: proxy, compact: dynamicTypeSize.isAccessibilitySize), topSafe: proxy.safeAreaInsets.top)
            .pinnedBottomBar {
                activeBottomBar(hasNobodyToAlert: hasNobodyToAlert)
            }
        }
        .onAppear {
            if ResolvedDemo.delivery != nil { model.emergency.markSafe() }
            syncReachedHaptics(attempts: attempts, announce: false)
            if !hasAnnouncedAlerting {
                hasAnnouncedAlerting = true
                let announcement = hasNobodyToAlert
                    ? "No one is in your circle. Call \(model.emergencyNumber) for help."
                    : (needsDirectFallback
                        ? "Reach your circle directly. Call or text your contacts below."
                        : "Your circle is being alerted.")
                UIAccessibility.post(notification: .announcement, argument: announcement)
            }
        }
        .onChange(of: attempts) { _, updated in
            syncReachedHaptics(attempts: updated, announce: true)
        }
        .onChange(of: model.emergency.state.automatedAlertsFailed) { _, failed in
            guard failed else { return }
            Haptics.shared.error()
            UIAccessibility.post(
                notification: .announcement,
                argument: "We couldn't reach your circle. Call or text them yourself, or call \(model.emergencyNumber)."
            )
        }
    }

    private func headerSection(
        event: EmergencyEvent,
        since: Date,
        remote: RemoteStatus,
        hasNobodyToAlert: Bool,
        needsDirectFallback: Bool,
        responder: Responder?,
        attempts: [ContactAttempt]
    ) -> some View {
        let automatedAlertsFailed = model.emergency.state.automatedAlertsFailed
        // Once someone has answered, that is what the person most needs to see; the pill stays ALERTING.
        let responded = automatedAlertsFailed ? nil : responder
        return VStack(alignment: .leading, spacing: Spacing.m) {
            HStack(spacing: Spacing.m) {
                if hasNobodyToAlert {
                    StatusPill("No circle", tone: .amber, systemImage: "person.slash.fill", isLive: false)
                } else if needsDirectFallback {
                    StatusPill("Direct alert", tone: .amber, systemImage: "exclamationmark.triangle.fill", isLive: false)
                } else {
                    StatusPill.alerting
                }

                Spacer(minLength: Spacing.s)

                TimelineView(.periodic(from: since, by: 15)) { context in
                    TelemetryLabel(elapsedText(since: since, now: context.date), color: Color.rm.textSecondary)
                }
            }

            Text(responded.map { "\($0.name) responded" }
                 ?? headerTitle(hasNobodyToAlert: hasNobodyToAlert, needsDirectFallback: needsDirectFallback,
                                automatedAlertsFailed: automatedAlertsFailed))
                .textStyle(.screenTitle)
                .foregroundStyle(Color.rm.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            // At accessibility sizes every lede follows the contact rows (see activeAlertingView).
            if !isLargeText || hasNobodyToAlert {
                lede(event: event, remote: remote, hasNobodyToAlert: hasNobodyToAlert, responder: responded,
                     attempts: attempts)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .eclipseScrim(.radial)
    }

    private var isLargeText: Bool { dynamicTypeSize.isAccessibilitySize }

    struct Responder { let name: String; let at: Date }

    /// When a contact responded: the server's time, or for a response recorded without one, the attempt's own.
    private func responseTime(_ attempt: ContactAttempt) -> Date? {
        attempt.respondedAt ?? (attempt.status == .reached ? attempt.updatedAt : nil)
    }

    /// The first person to respond (pressed 1 on the call or replied to the text), and when.
    private func firstResponder(_ attempts: [ContactAttempt]) -> Responder? {
        attempts
            .compactMap { attempt -> Responder? in
                guard let at = responseTime(attempt),
                      let contact = model.data.contacts.first(where: { $0.id == attempt.contactID }) else { return nil }
                return Responder(name: EmergencyHelpers.firstName(of: contact.name), at: at)
            }
            .min { $0.at < $1.at }
    }

    /// The line under the headline. Once someone has answered: who and when, then what is still happening to
    /// everyone else, read only from their attempts. Otherwise what is happening. Above the rows at reading
    /// sizes; after them at accessibility sizes, where the headline and the row already say who answered and
    /// when, so only what is still happening remains.
    @ViewBuilder
    private func lede(event: EmergencyEvent, remote: RemoteStatus, hasNobodyToAlert: Bool,
                      responder: Responder?, attempts: [ContactAttempt]) -> some View {
        if let responder {
            TimelineView(.periodic(from: responder.at, by: 30)) { context in
                let answered = "\(responder.name) answered the alert \(sentAgo(responder.at, now: context.date))."
                let rest = whatIsStillHappening(attempts)
                Text(isLargeText ? (rest ?? answered) : [answered, rest].compactMap { $0 }.joined(separator: " "))
                    .textStyle(.callout)
                    .foregroundStyle(Color.rm.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            headerDetailText(event: event, remote: remote, hasNobodyToAlert: hasNobodyToAlert)
        }
    }

    /// Everyone who hasn't answered, by where their own attempt stands: still being alerted (queued or being
    /// called), not reached (failed), or, when neither, all texted. Nothing the rows don't show.
    private func whatIsStillHappening(_ attempts: [ContactAttempt]) -> String? {
        let byID = Dictionary(attempts.map { ($0.contactID, $0) }, uniquingKeysWith: { _, latest in latest })
        var inProgress: [String] = [], failed: [String] = [], texted = 0, others = 0
        for contact in model.data.contacts {
            let attempt = byID[contact.id]
            if let attempt, responseTime(attempt) != nil { continue }
            others += 1
            let name = EmergencyHelpers.firstName(of: contact.name)
            switch attempt?.status {
            case nil, .queued?, .calling?: inProgress.append(name)
            case .failed?: failed.append(name)
            case .texted?: texted += 1
            case .reached?: break
            }
        }
        var parts: [String] = []
        if !inProgress.isEmpty { parts.append("Still alerting \(inProgress.formatted()).") }
        if !failed.isEmpty { parts.append("Couldn't reach \(failed.formatted()).") }
        if parts.isEmpty, others > 0, texted == others { parts.append("Everyone else has been texted.") }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private func headerDetailText(event: EmergencyEvent, remote: RemoteStatus, hasNobodyToAlert: Bool) -> some View {
        Text(headerDetail(event: event, remote: remote, hasNobodyToAlert: hasNobodyToAlert,
                          automatedAlertsFailed: model.emergency.state.automatedAlertsFailed))
            .textStyle(.callout)
            .foregroundStyle(isAmberDetail(remote: remote) ? Color.rm.amber : Color.rm.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func headerTitle(hasNobodyToAlert: Bool, needsDirectFallback: Bool, automatedAlertsFailed: Bool) -> String {
        if hasNobodyToAlert {
            return "Call \(model.emergencyNumber) for help"
        }
        if automatedAlertsFailed {
            return "We couldn't reach your circle"
        }
        if needsDirectFallback {
            return "Reach your circle directly"
        }
        return "Your circle is being alerted"
    }

    private func headerDetail(
        event: EmergencyEvent,
        remote: RemoteStatus,
        hasNobodyToAlert: Bool,
        automatedAlertsFailed: Bool
    ) -> String {
        if hasNobodyToAlert {
            return "No one is in your circle to alert automatically. Call \(model.emergencyNumber) directly if you need help."
        }
        if automatedAlertsFailed {
            return "None of our calls or texts got through. Call or text them yourself below, or call \(model.emergencyNumber) if you need help now."
        }
        switch remote {
        case .confirmed:
            if let first = model.data.contacts.first {
                let name = EmergencyHelpers.firstName(of: first.name)
                // At accessibility sizes the lede stays short so the contact rows fit above the slide.
                if dynamicTypeSize.isAccessibilitySize {
                    return model.data.contacts.count == 1
                        ? "Calling and texting \(name)."
                        : "Calling \(name), texting everyone."
                }
                if model.data.contacts.count == 1 {
                    return "We're calling and texting \(name) with your location. \(event.kind.selfReason)."
                }
                return "We're calling \(name) first, then texting everyone your location. \(event.kind.selfReason)."
            }
            return "We're alerting your circle with your location."
        case .pending:
            return "Connecting to our servers. Call or text your circle directly below if you need help right now."
        case .failing:
            return model.isOnline
                ? "We couldn't reach our servers yet and we're still trying. Call or text your circle directly below."
                : "You're offline. Call or text your circle directly below while we keep trying."
        case .refused(let refusal):
            return refusal.message
        case .noCircle:
            return "No one is in your circle to alert automatically."
        }
    }

    private func isAmberDetail(remote: RemoteStatus) -> Bool {
        switch remote {
        case .refused, .noCircle: true
        case .confirmed, .pending, .failing: false
        }
    }

    // MARK: - Direct Fallback (Unconfirmed / Refused Backend)

    private func directFallbackCard(event: EmergencyEvent, remote: RemoteStatus) -> some View {
        let firstContact = model.data.contacts.first
        return GlassCard(padding: Spacing.l, edgeTint: Color.rm.amber) {
            VStack(alignment: .leading, spacing: Spacing.m) {
                TelemetryLabel("Reach your circle now", color: Color.rm.amber, systemImage: "exclamationmark.triangle.fill")

                if case .refused(let refusal) = remote {
                    Text(refusal.message)
                        .textStyle(.footnote)
                        .foregroundStyle(Color.rm.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let firstContact {
                    directCallButton(for: firstContact)
                }

                directTextButton {
                    EmergencyHelpers.fallbackMessageBody(
                        senderName: model.data.user?.name ?? "",
                        kind: event.kind,
                        location: activeLocation
                    )
                }

                if let messageFallbackNote {
                    Text(messageFallbackNote)
                        .textStyle(.footnote)
                        .foregroundStyle(Color.rm.amber)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: - Contacts List

    private func contactsSection(attempts: [ContactAttempt]) -> some View {
        let attemptByContactID = Dictionary(
            attempts.map { ($0.contactID, $0) },
            uniquingKeysWith: { _, latest in latest }
        )

        return VStack(alignment: .leading, spacing: Spacing.m) {
            // The rows speak for themselves; at accessibility sizes the label's line goes to the first row.
            if !isLargeText {
                TelemetryLabel("Contacts", color: Color.rm.textSecondary)
            }

            GlassCard(padding: Spacing.l) {
                // Ticks so "responded · 2 min ago" stays true while the screen is open.
                TimelineView(.periodic(from: .now, by: 30)) { context in
                VStack(spacing: 0) {
                    ForEach(Array(model.data.contacts.enumerated()), id: \.element.id) { index, contact in
                        let attempt = attemptByContactID[contact.id]
                        let mapped = mapStatus(attempt, now: context.date)

                        ContactRow(
                            name: contact.name,
                            relationship: contact.relationship,
                            status: mapped.status,
                            statusDetail: mapped.detail,
                            isEmbedded: true
                        )

                        if index < model.data.contacts.count - 1 {
                            Divider()
                                .overlay(Color.rm.line)
                        }
                    }
                }
                }
            }
        }
    }

    /// A response (they pressed 1 or replied) is its own fact and wins over where the call or text stands:
    /// the row says they responded, and when.
    private func mapStatus(_ attempt: ContactAttempt?, now: Date) -> (status: ContactAlertStatus, detail: String?) {
        guard let attempt else { return (.queued, nil) }
        if let respondedAt = responseTime(attempt) {
            return (.responded, sentAgo(respondedAt, now: now).capitalizedFirst)
        }
        switch attempt.status {
        case .queued: return (.queued, nil)
        case .calling: return (.calling, nil)
        case .reached: return (.responded, nil)
        case .texted: return (.texted, nil)
        case .failed(let reason):
            let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            return (.failed, trimmed.isEmpty ? nil : trimmed)
        }
    }

    // MARK: - Location Card

    /// The last fix the server acknowledged for this emergency: what the circle can actually see.
    private var sharedLocation: SharedLocation? {
        guard let shared = model.emergency.lastSharedLocation, shared.coordinate.isValidLocation else { return nil }
        return shared
    }

    /// What the card names: the shared fix when there is one, otherwise what this iPhone knows.
    private var displayedLocation: Coordinate? {
        sharedLocation?.coordinate ?? activeLocation
    }

    /// Says "shared" only of a fix the server has acknowledged, and says when a newer local fix has not
    /// reached it yet.
    private func locationCard(remote: RemoteStatus) -> some View {
        let shared = sharedLocation
        let local = activeLocation
        let isRefused: Bool = if case .refused = remote { true } else { false }
        let hasUnsentNewerFix = if let shared, let local { local.timestamp > shared.coordinate.timestamp } else { false }
        // Delivery is neutral (green means safe only); amber when it isn't going out.
        let tone: StatusTone = shared != nil ? .neutral : (local == nil || isRefused ? .amber : .neutral)

        return GlassCard(padding: Spacing.l) {
            HStack(spacing: Spacing.m) {
                ZStack {
                    Circle()
                        .fill(tone.softBackground)
                    Image(systemName: shared == nil && local == nil ? "location.slash.fill" : "location.fill")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(tone.foreground)
                }
                .frame(width: Metrics.avatarSize, height: Metrics.avatarSize)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: Spacing.xs) {
                    if let shared {
                        Text("Sharing your location")
                            .textStyle(.headline)
                            .foregroundStyle(Color.rm.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        TimelineView(.periodic(from: shared.acknowledgedAt, by: 15)) { context in
                            Text("\(placeLine(for: shared.coordinate)), sent \(sentAgo(shared.acknowledgedAt, now: context.date))")
                                .textStyle(.footnote)
                                .foregroundStyle(Color.rm.textSecondary)
                                .contentTransition(.numericText())
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if hasUnsentNewerFix {
                            Text("Your newer position hasn't been sent yet.")
                                .textStyle(.footnote)
                                .foregroundStyle(Color.rm.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } else if let local {
                        Text("Your location: \(placeLine(for: local))")
                            .textStyle(.headline)
                            .foregroundStyle(Color.rm.textPrimary)
                            .contentTransition(.numericText())
                            .fixedSize(horizontal: false, vertical: true)
                        Text(isRefused ? "Could not be sent" : "Not sent yet")
                            .textStyle(.footnote)
                            .foregroundStyle(isRefused ? Color.rm.amber : Color.rm.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("Location unavailable")
                            .textStyle(.headline)
                            .foregroundStyle(Color.rm.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("This iPhone has no location to send yet.")
                            .textStyle(.footnote)
                            .foregroundStyle(Color.rm.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// The place name resolves for the displayed fix; any other fix is named by its coordinates.
    private func placeLine(for coordinate: Coordinate) -> String {
        let name = coordinate == displayedLocation ? placeName : nil
        return "\(name ?? coordinate.formattedCoordinates), \(coordinate.formattedAccuracy.lowercased())"
    }

    private func sentAgo(_ date: Date, now: Date) -> String {
        guard now.timeIntervalSince(date) >= 60 else { return "just now" }
        return date.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated))
    }

    // MARK: - Bottom Action Bar

    private func activeBottomBar(hasNobodyToAlert: Bool) -> some View {
        // Ending an alert tells the circle, so it is a slide, never a tap.
        VStack(spacing: Spacing.m) {
            SlideToCancel(
                label: hasNobodyToAlert ? "Slide to end the alert" : "Slide to tell your circle you're safe",
                accessibilityActionLabel: "I'm safe"
            ) {
                model.emergency.markSafe()
            }

            PrimaryButton("Call \(model.emergencyNumber)", systemImage: "phone.fill") {
                Haptics.shared.selection()
                if let url = EmergencyHelpers.phoneURL(for: model.emergencyNumber) {
                    openURL(url)
                }
            }
        }
        .padding(.horizontal, Spacing.gutter)
        .padding(.top, Spacing.m)
        .padding(.bottom, Spacing.l)
    }

    // MARK: - Resolved (Marked Safe)

    private var delivery: ResolutionDelivery? {
        ResolvedDemo.delivery ?? model.emergency.state.resolutionDelivery
    }

    private var markedSafeCopy: ResolvedCopy {
        ResolvedCopy.markedSafe(delivery ?? .sending, receipts: allClearReceipts,
                                awaitsRecipients: model.emergency.allClearAwaitsRecipients,
                                hadNobodyToTell: model.emergency.allClearHadNobodyToTell)
    }

    private var allClearReceipts: [AllClearReceipt] {
        delivery == .delivered ? model.emergency.allClearReceipts : []
    }

    private var safeMessageBody: String {
        EmergencyHelpers.safeMessageBody(senderName: model.data.user?.name ?? "")
    }

    /// The first person whose all-clear failed and who can be called: their call leads.
    private var firstFailedToCall: EmergencyContact? {
        allClearReceipts.first { if case .failed = $0.state { $0.canCall } else { false } }?.contact
    }

    /// Texting the circle directly is offered whenever the all-clear may not reach them.
    private var offersDirectText: Bool {
        guard !model.data.contacts.isEmpty else { return false }
        switch delivery {
        case .retrying: return true
        case .refused(let refusal): return refusal.code != Refusal.alreadyEnded
        default: return false
        }
    }

    private var markedSafeView: some View {
        // While the all-clear isn't through, texting the circle is the thing to do; a failed text already
        // leads with that person's call.
        let textLeads = offersDirectText
            && !allClearReceipts.contains { if case .failed = $0.state { true } else { false } }
        return ResolvedEmergencyView(copy: markedSafeCopy, receipts: allClearReceipts, actionsLead: textLeads) {
            model.emergency.dismiss()
        } failedActions: { contact, role in
            VStack(spacing: Spacing.s) {
                if role != .leadPinned {
                    directCallButton(for: contact, isPrimary: role == .leads)
                }
                // No "Text" for a number that can't receive texts.
                if allClearReceipts.first(where: { $0.contact?.id == contact.id })?.canText ?? true {
                    directTextButton(to: contact) { safeMessageBody }
                }
            }
        } primary: {
            // The one primary action, pinned at accessibility sizes: the first failed contact's call, else
            // texting the circle while the all-clear isn't through.
            if let first = firstFailedToCall {
                directCallButton(for: first, isPrimary: true)
            } else if textLeads {
                directTextButton(isPrimary: true) { safeMessageBody }
            }
        } actions: {
            // At accessibility sizes a leading "Text your circle" is pinned instead.
            if offersDirectText && !(textLeads && dynamicTypeSize.isAccessibilitySize) {
                directTextButton(isPrimary: textLeads) { safeMessageBody }
                    .padding(.top, Spacing.s)
            }

            if let messageFallbackNote {
                Text(messageFallbackNote)
                    .textStyle(.footnote)
                    .foregroundStyle(Color.rm.amber)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Helpers

    private func syncReachedHaptics(attempts: [ContactAttempt], announce: Bool) {
        for attempt in attempts where attempt.hasResponded || attempt.status == .reached {
            guard !reachedContactIDs.contains(attempt.contactID) else { continue }
            reachedContactIDs.insert(attempt.contactID)
            if announce {
                Haptics.shared.contactReached()
                if let contact = model.data.contacts.first(where: { $0.id == attempt.contactID }) {
                    UIAccessibility.post(
                        notification: .announcement,
                        argument: "\(EmergencyHelpers.firstName(of: contact.name)) responded."
                    )
                }
            }
        }
    }

    /// `isPrimary` when calling this person is the screen's one thing to do (their all-clear text failed).
    @ViewBuilder
    private func directCallButton(for contact: EmergencyContact, isPrimary: Bool = false) -> some View {
        if let phoneURL = EmergencyHelpers.phoneURL(for: contact.phone) {
            let title = "Call \(EmergencyHelpers.firstName(of: contact.name))"
            let call = {
                Haptics.shared.selection()
                openURL(phoneURL)
            }
            if isPrimary {
                PrimaryButton(title, systemImage: "phone.fill", action: call)
            } else {
                SecondaryButton(title, systemImage: "phone.fill", action: call)
            }
        }
    }

    /// `isPrimary` when texting is the screen's one thing to do (the all-clear isn't through yet).
    @ViewBuilder
    private func directTextButton(
        to contact: EmergencyContact? = nil,
        isPrimary: Bool = false,
        body: @escaping () -> String
    ) -> some View {
        let title = contact.map { "Text \(EmergencyHelpers.firstName(of: $0.name))" } ?? "Text your circle"
        let send = {
            let recipients = contact.map { [$0.phone] } ?? model.data.contacts.map(\.phone)
            openFallbackMessageComposer(body: body(), recipients: recipients)
        }
        if isPrimary {
            PrimaryButton(title, systemImage: "message.fill", action: send)
        } else {
            SecondaryButton(title, systemImage: "message.fill", action: send)
        }
    }

    private func openFallbackMessageComposer(body: String, recipients: [String]) {
        Haptics.shared.selection()
        messageFallbackNote = nil
        let recipients = recipients.filter { !$0.isEmpty }
        guard !recipients.isEmpty else {
            messageFallbackNote = "No phone numbers are saved in your circle."
            Haptics.shared.error()
            return
        }

        if MessageComposerSheet.canSendText {
            messageDraft = MessageDraft(recipients: recipients, body: body)
        } else {
            UIPasteboard.general.string = body
            messageFallbackNote = "Messages isn't set up on this device. Your message was copied so you can paste it into any app."
            Haptics.shared.error()
        }
    }

    private func elapsedText(since: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(since)))
        if seconds < 60 {
            return "Just now"
        }
        let minutes = seconds / 60
        return "\(minutes)m active"
    }

    private func resolveLocationName() async {
        guard let coordinate = displayedLocation else {
            placeName = nil
            return
        }
        if let cached = PlaceNameCache.shared.cachedPlace(for: coordinate) {
            placeName = cached.shortName
            return
        }
        if let resolved = await PlaceNameCache.shared.resolve(for: coordinate) {
            placeName = resolved.shortName
        }
    }
}

// MARK: - Previews

#Preview("Alerting · Active") {
    AlertingView()
        .previewApp(.alerting)
}

#Preview("Alerting · AX3") {
    AlertingView()
        .previewApp(.alerting)
        .environment(\.dynamicTypeSize, .accessibility3)
}

private extension String {
    /// "just now" → "Just now", for a phrase that starts a line.
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
