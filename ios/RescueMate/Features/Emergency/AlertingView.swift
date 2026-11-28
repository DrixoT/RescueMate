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

    @State private var placeName: String?
    @State private var reachedContactIDs: Set<String> = []
    @State private var messageDraft: MessageDraft?
    @State private var messageFallbackNote: String?
    @State private var hasAnnouncedAlerting = false
    @State private var hasRevealedResolved = false

    private var eclipseState: EclipseState {
        switch model.emergency.state {
        case .alerting:
            return .alerting
        case .resolved:
            guard model.data.settings.isProtectionOn else { return .paused }
            return .guarding(heartRate: model.emergency.heartRate.map { Double($0.bpm) })
        case .countdown:
            return .countdown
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
                    .transition(.opacity)
            case .resolved(let event, .markedSafe, _, let remote):
                markedSafeView(event: event, remote: remote)
                    .transition(.opacity)
            default:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .eclipse(eclipseState)
        .animation(Motion.resolved(Motion.morph, reduceMotion: reduceMotion), value: isResolved)
        .task(id: activeLocation) {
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
                        needsDirectFallback: needsDirectFallback
                    )

                    if needsDirectFallback {
                        directFallbackCard(event: event, remote: remote)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }

                    if !hasNobodyToAlert {
                        contactsSection(attempts: attempts)
                        locationCard(remote: remote)
                    }
                }
                .padding(.horizontal, Spacing.gutter)
                .padding(.top, EmergencyHelpers.alertingContentTop(in: proxy))
                .padding(.bottom, Spacing.section)
                .animation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion), value: needsDirectFallback)
            }
            .scrollContentBackground(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .background(alignment: .top) {
                EclipseScrim(placement: .top)
                    .frame(height: Metrics.scrimEdgeHeight)
                    .ignoresSafeArea(edges: .top)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                activeBottomBar(hasNobodyToAlert: hasNobodyToAlert)
            }
        }
        .onAppear {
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
    }

    private func headerSection(
        event: EmergencyEvent,
        since: Date,
        remote: RemoteStatus,
        hasNobodyToAlert: Bool,
        needsDirectFallback: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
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

            Text(headerTitle(hasNobodyToAlert: hasNobodyToAlert, needsDirectFallback: needsDirectFallback))
                .textStyle(.screenTitle)
                .foregroundStyle(Color.rm.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            Text(headerDetail(event: event, remote: remote, hasNobodyToAlert: hasNobodyToAlert))
                .textStyle(.callout)
                .foregroundStyle(isAmberDetail(remote: remote) ? Color.rm.amber : Color.rm.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .eclipseScrim(.radial)
    }

    private func headerTitle(hasNobodyToAlert: Bool, needsDirectFallback: Bool) -> String {
        if hasNobodyToAlert {
            return "Call \(model.emergencyNumber) for help"
        }
        if needsDirectFallback {
            return "Reach your circle directly"
        }
        return "Your circle is being alerted"
    }

    private func headerDetail(
        event: EmergencyEvent,
        remote: RemoteStatus,
        hasNobodyToAlert: Bool
    ) -> String {
        if hasNobodyToAlert {
            return "No one is in your circle to alert automatically. Call \(model.emergencyNumber) directly if you need help."
        }
        switch remote {
        case .confirmed:
            if let first = model.data.contacts.first {
                let name = EmergencyHelpers.firstName(of: first.name)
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
        let borderColor = contrast == .increased
            ? Color.rm.amber
            : Color.rm.amber.opacity(Metrics.wordmarkInnerGlowOpacity)

        return GlassCard(padding: Spacing.l, borderColor: borderColor, elevated: true) {
            VStack(alignment: .leading, spacing: Spacing.m) {
                TelemetryLabel("Reach your circle now", color: Color.rm.amber, systemImage: "exclamationmark.triangle.fill")

                if case .refused(let refusal) = remote {
                    Text(refusal.message)
                        .textStyle(.footnote)
                        .foregroundStyle(Color.rm.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let firstContact, let phoneURL = EmergencyHelpers.phoneURL(for: firstContact.phone) {
                    SecondaryButton(
                        "Call \(EmergencyHelpers.firstName(of: firstContact.name))",
                        systemImage: "phone.fill"
                    ) {
                        Haptics.shared.selection()
                        openURL(phoneURL)
                    }
                }

                SecondaryButton("Text your circle", systemImage: "message.fill") {
                    openFallbackMessageComposer(
                        body: EmergencyHelpers.fallbackMessageBody(
                            senderName: model.data.user?.name ?? "",
                            kind: event.kind,
                            location: activeLocation,
                            medicalSummary: model.data.settings.sharesMedicalDetails ? model.data.medical.summary : nil
                        )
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
            TelemetryLabel("Contacts", color: Color.rm.textSecondary)

            GlassCard(padding: Spacing.l) {
                VStack(spacing: 0) {
                    ForEach(Array(model.data.contacts.enumerated()), id: \.element.id) { index, contact in
                        let attempt = attemptByContactID[contact.id]
                        let mapped = mapStatus(attempt?.status)

                        ContactRow(
                            name: contact.name,
                            relationship: contact.relationship,
                            status: mapped.status,
                            statusDetail: mapped.detail,
                            isEmbedded: true
                        )
                        .staggerReveal(index: index)

                        if index < model.data.contacts.count - 1 {
                            Divider()
                                .overlay(Color.rm.line)
                        }
                    }
                }
            }
        }
    }

    private func mapStatus(_ status: ContactAttempt.Status?) -> (status: ContactAlertStatus, detail: String?) {
        guard let status else { return (.queued, nil) }
        switch status {
        case .queued: return (.queued, nil)
        case .calling: return (.calling, nil)
        case .reached: return (.reached, nil)
        case .texted: return (.texted, nil)
        case .failed(let reason):
            let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            return (.failed, trimmed.isEmpty ? nil : trimmed)
        }
    }

    // MARK: - Location Card

    /// Says the location is shared only once the backend has this emergency; until then it shows
    /// what this iPhone knows and that it has not been sent.
    private func locationCard(remote: RemoteStatus) -> some View {
        let coordinate = activeLocation
        let isShared = coordinate != nil && remote == .confirmed
        let isRefused: Bool = if case .refused = remote { true } else { false }
        let tone: StatusTone = coordinate == nil || isRefused ? .amber : (isShared ? .signal : .neutral)

        return GlassCard(padding: Spacing.l) {
            HStack(spacing: Spacing.m) {
                ZStack {
                    Circle()
                        .fill(tone.softBackground)
                    Image(systemName: coordinate == nil ? "location.slash.fill" : "location.fill")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(tone.foreground)
                }
                .frame(width: Metrics.avatarSize, height: Metrics.avatarSize)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: Spacing.xs) {
                    if let coordinate {
                        let place = "\(placeName ?? coordinate.formattedCoordinates), \(coordinate.formattedAccuracy.lowercased())"
                        Text(isShared ? "Sharing your live location" : "Your location: \(place)")
                            .textStyle(.headline)
                            .foregroundStyle(Color.rm.textPrimary)
                            .contentTransition(.numericText())
                            .fixedSize(horizontal: false, vertical: true)
                        Text(isShared ? place : (isRefused ? "Could not be sent" : "Not sent yet"))
                            .textStyle(.footnote)
                            .foregroundStyle(isRefused ? Color.rm.amber : Color.rm.textSecondary)
                            .contentTransition(.numericText())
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
        .padding(.top, Spacing.xl)
        .padding(.bottom, Spacing.l)
        .background(alignment: .bottom) {
            BottomFade()
                .ignoresSafeArea(edges: .bottom)
        }
    }

    // MARK: - Resolved (Marked Safe)

    private func markedSafeView(event: EmergencyEvent, remote: RemoteStatus) -> some View {
        let record = model.data.history.first { $0.id == event.id }
        let notifiedNames = notifiedFirstNames(from: record)
        let isEmptyCircle = remote == .noCircle

        return VStack(spacing: 0) {
            Spacer(minLength: Spacing.hero)

            VStack(spacing: Spacing.l) {
                StatusPill(
                    isEmptyCircle ? "Ended" : "Marked safe",
                    tone: .signal,
                    systemImage: "checkmark.circle.fill",
                    isLive: false
                )

                Text(isEmptyCircle ? "Alert ended" : "You're marked safe")
                    .textStyle(.screenTitle)
                    .foregroundStyle(Color.rm.textPrimary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)

                Text(markedSafeSummary(notifiedNames: notifiedNames, remote: remote))
                    .textStyle(.body)
                    .foregroundStyle(Color.rm.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                if let deliveryNote = markedSafeDeliveryNote(remote: remote) {
                    Text(deliveryNote)
                        .textStyle(.footnote)
                        .foregroundStyle(remote == .pending ? Color.rm.textTertiary : Color.rm.amber)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if case .failing = remote, !model.data.contacts.isEmpty {
                    SecondaryButton("Text your circle", systemImage: "message.fill") {
                        openFallbackMessageComposer(
                            body: EmergencyHelpers.safeMessageBody(senderName: model.data.user?.name ?? "")
                        )
                    }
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
            .padding(.horizontal, Spacing.gutter)
            .eclipseScrim(.radial)
            .opacity(hasRevealedResolved || reduceMotion ? 1 : 0)
            .offset(y: hasRevealedResolved || reduceMotion ? 0 : Motion.staggerRise)

            Spacer(minLength: Spacing.hero)

            PrimaryButton("Return to Guard") {
                Haptics.shared.selection()
                model.emergency.dismiss()
            }
            .padding(.horizontal, Spacing.gutter)
            .padding(.bottom, Spacing.l)
            .background(alignment: .bottom) {
                BottomFade()
                    .ignoresSafeArea(edges: .bottom)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            let announcement = isEmptyCircle
                ? "Alert ended."
                : markedSafeSummary(notifiedNames: notifiedNames, remote: remote)
            UIAccessibility.post(notification: .announcement, argument: announcement)
            withAnimation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion)) {
                hasRevealedResolved = true
            }
        }
    }

    private func notifiedFirstNames(from record: EmergencyRecord?) -> [String] {
        guard let record, !record.attempts.isEmpty else { return [] }
        let contactedIDs = Set(
            record.attempts.compactMap { attempt -> String? in
                switch attempt.status {
                case .reached, .texted, .calling: return attempt.contactID
                case .queued, .failed: return nil
                }
            }
        )
        let matched = model.data.contacts
            .filter { contactedIDs.contains($0.id) }
            .map { EmergencyHelpers.firstName(of: $0.name) }
        return matched
    }

    private func markedSafeSummary(notifiedNames: [String], remote: RemoteStatus) -> String {
        if remote == .noCircle {
            return "No one was in your circle to notify."
        }
        if notifiedNames.isEmpty {
            // Covers a cancel that arrived after alerting began as well as marking safe immediately.
            return "Your circle had already been alerted and has now been told you're safe."
        }
        return "We've told \(EmergencyHelpers.joinNames(notifiedNames)) that you're safe."
    }

    private func markedSafeDeliveryNote(remote: RemoteStatus) -> String? {
        switch remote {
        case .confirmed, .noCircle:
            return nil
        case .pending:
            return "Sending the all-clear to your circle now."
        case .failing:
            return "We'll finish sending the all-clear as soon as you're back online, or you can text your circle directly."
        case .refused(let refusal):
            return refusal.message
        }
    }

    // MARK: - Helpers

    private func syncReachedHaptics(attempts: [ContactAttempt], announce: Bool) {
        for attempt in attempts where attempt.status == .reached {
            guard !reachedContactIDs.contains(attempt.contactID) else { continue }
            reachedContactIDs.insert(attempt.contactID)
            if announce {
                Haptics.shared.contactReached()
                if let contact = model.data.contacts.first(where: { $0.id == attempt.contactID }) {
                    UIAccessibility.post(
                        notification: .announcement,
                        argument: "\(EmergencyHelpers.firstName(of: contact.name)) was reached."
                    )
                }
            }
        }
    }

    private func openFallbackMessageComposer(body: String) {
        Haptics.shared.selection()
        messageFallbackNote = nil
        let recipients = model.data.contacts.map(\.phone).filter { !$0.isEmpty }
        guard !recipients.isEmpty else {
            messageFallbackNote = "No phone numbers are saved in your circle."
            Haptics.shared.error()
            return
        }

        if MessageComposerSheet.canSendText {
            messageDraft = MessageDraft(recipients: recipients, body: body)
        } else {
            UIPasteboard.general.string = body
            messageFallbackNote = "Messages isn't set up on this device. Your alert message was copied so you can paste it into any app."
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
        guard let coordinate = activeLocation else {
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
