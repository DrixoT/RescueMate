import RescueMateCore
import SwiftUI

/// The Assist tab: talk to the assistant through the Eclipse, read the conversation below it, or type.
struct AssistView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        #if DEBUG
        if let demo = AssistDemo.launched {
            AssistScreen(assistant: demo.assistant(), autoStart: demo.autoStarts, scriptedReason: { demo.scriptedReason })
        } else {
            AssistScreen(assistant: app.env.assistant, autoStart: AssistDemo.autoStartsWithScreen)
        }
        #else
        AssistScreen(assistant: app.env.assistant)
        #endif
    }
}

struct AssistScreen: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL

    @State private var model: AssistModel
    @State private var draft = ""
    @FocusState private var isComposing: Bool
    /// Bottom of the orb's caption, in this view's coordinates; the transcript starts below it.
    /// Where the orb's caption is centred, and how tall it is: the transcript starts below its foot, so at
    /// large text the first reply never sits under the caption or in the orb's fade.
    @State private var captionCenterY: CGFloat = 0
    @State private var captionHeight: CGFloat = 0
    private var orbClearance: CGFloat { captionCenterY + captionHeight / 2 + Spacing.s }
    @State private var topBarHeight: CGFloat = 0
    @State private var scroll = ScrollPosition(edge: .bottom)
    @State private var isPinnedToLatest = true
    @State private var hasUnseenLines = false
    private let autoStart: Bool
    private let emergencyNumber = EmergencyNumber.local

    init(
        assistant: any VoiceAssistant,
        autoStart: Bool = false,
        scriptedReason: @escaping () -> String? = { OnDeviceVoiceAssistant.scriptedReason }
    ) {
        _model = State(initialValue: AssistModel(assistant: assistant, scriptedReason: scriptedReason))
        self.autoStart = autoStart
    }

    private var fluid: Animation { Motion.resolved(Motion.fluid, reduceMotion: reduceMotion) }

    /// At accessibility sizes the orb gives the sky back (the calm `ambient`, as the emergency screens do) and
    /// the talk control and its caption become the first rows of the transcript, so the conversation can never
    /// sit under them: they scroll with it.
    private var isLargeText: Bool { dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        ZStack(alignment: .top) {
            EclipseScrim(placement: .full)
                .ignoresSafeArea()
                .opacity(isComposing ? 1 : 0)
            if !isLargeText {
                orbLayer
                    .opacity(isComposing ? 0 : 1)
                    .allowsHitTesting(!isComposing)
            }
            VStack(spacing: 0) {
                topBar
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { topBarHeight = $0 }
                Color.clear
                    .frame(height: isComposing || isLargeText ? 0 : max(0, orbClearance - topBarHeight))
                    .accessibilityHidden(true)
                transcript
                if let problem = model.problem {
                    problemView(problem)
                        .padding(.horizontal, Spacing.gutter)
                        .padding(.bottom, Spacing.m)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
                // Where the words go, said just above where they are typed.
                if model.mode != nil {
                    modePill
                        .padding(.bottom, Spacing.m)
                }
                composer
                    .padding(.horizontal, Spacing.gutter)
                    .padding(.bottom, Spacing.m)
            }
        }
        .animation(fluid, value: isComposing)
        .animation(fluid, value: model.problem)
        .animation(fluid, value: model.mode)
        .toolbar(.hidden, for: .navigationBar)
        .background { VoiceEclipse(model: model, isLargeText: isLargeText) }
        .task { await model.run() }
        .task {
            if autoStart { await model.start() }
        }
        .onDisappear { Task { await model.stop() } }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { Task { await model.stop() } }
        }
    }

    // MARK: Top bar

    /// The title sits where Circle's and You's do (`ScreenScaffold`), with the local emergency number beside it,
    /// one tap away in every state: first use, conversation and typing. When the two don't fit on one line (large
    /// text), the call goes under the title.
    private var topBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Spacing.m) {
                title
                Spacer(minLength: Spacing.s)
                callButton
            }
            VStack(alignment: .leading, spacing: Spacing.s) {
                title
                    .fixedSize(horizontal: false, vertical: true)
                callButton
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Spacing.gutter)
        .padding(.top, Spacing.l)
        .padding(.bottom, Spacing.m)
    }

    private var title: some View {
        Text("Assistant")
            .textStyle(.screenTitle)
            .foregroundStyle(Color.rm.textPrimary)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var modePill: some View {
        switch model.mode {
        case .online: StatusPill.online
        // Neutral: green means safe and `ice` is the assistant's voice, so where the words go is plain status.
        case .onDevice: StatusPill("On device", tone: .neutral, systemImage: "iphone", isLive: true)
        case nil: EmptyView()
        }
    }

    private var callButton: some View {
        EmergencyCallButton(number: emergencyNumber)
    }

    // MARK: Orb

    /// The orb is the Eclipse itself; this layer puts the tap target and its caption exactly over it.
    private var orbLayer: some View {
        GeometryReader { proxy in
            let orb = OrbFrame(proxy)
            ZStack {
                OrbControl(model: model, isThinking: isThinking, action: talk)
                    .frame(width: orb.diameter, height: orb.diameter)
                    .position(orb.center)

                orbCaption
                    .fixedSize()
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { captionHeight = $0 }
                    .position(x: orb.center.x, y: orb.captionY)
            }
        }
        .onGeometryChange(for: CGFloat.self) { OrbFrame($0).captionY } action: { captionCenterY = $0 }
        .ignoresSafeArea(.keyboard)
    }

    private var isThinking: Bool { model.state == .connecting && (!model.lines.isEmpty || !model.isSessionOn) }

    private var stateWord: String {
        switch model.state {
        case .idle: "Tap to talk"
        case .connecting: isThinking ? "Thinking" : "Starting"
        case .listening: "Listening"
        case .speaking: "Speaking"
        }
    }

    private var orbCaption: some View {
        HStack(spacing: Spacing.s) {
            TelemetryLabel(stateWord, large: true, color: model.state == .speaking ? Color.rm.ice : Color.rm.textSecondary)
                .id(stateWord)
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            if let start = model.sessionStart {
                Text(verbatim: "·")
                    .textStyle(.telemetryLarge)
                    .foregroundStyle(Color.rm.textTertiary)
                    .accessibilityHidden(true)
                SessionClock(start: start)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, Spacing.m)
        .eclipseScrim(.radial)
        .animation(fluid, value: stateWord)
        .animation(fluid, value: model.sessionStart)
    }

    /// The talk control at accessibility sizes: a ringed dark disc in the content, first in the transcript.
    private var inlineOrb: some View {
        VStack(spacing: Spacing.m) {
            OrbControl(model: model, isThinking: isThinking, action: talk)
                .frame(width: Metrics.assistInlineOrbSize, height: Metrics.assistInlineOrbSize)
                .background(Circle().fill(Color.rm.ink))
                .overlay(Circle().strokeBorder(Color.rm.pink, lineWidth: Stroke.ring).allowsHitTesting(false))
            orbCaption
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Transcript

    private var transcript: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.l) {
                if isLargeText && !isComposing {
                    inlineOrb
                }
                if let reason = model.scriptedReason {
                    scriptedNote(reason)
                }
                if model.lines.isEmpty {
                    introCard
                        .staggerReveal(index: 0)
                }
                ForEach(model.lines) { line in
                    TranscriptRow(line: line, isPartial: isPartial(line))
                        .transition(reduceMotion ? .opacity : .asymmetric(
                            insertion: .offset(y: Motion.staggerRise).combined(with: .opacity),
                            removal: .opacity
                        ))
                }
            }
            .padding(.horizontal, Spacing.gutter)
            .padding(.top, Spacing.section)
            .padding(.bottom, Spacing.l)
            .animation(fluid, value: model.lines.count)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .scrollPosition($scroll)
        // The intro and the first rows start at the top, below the fade; only a conversation pins to its latest
        // line (and new lines scroll to it).
        .defaultScrollAnchor(model.lines.isEmpty ? .top : .bottom)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y + geometry.containerSize.height >= geometry.contentSize.height - Spacing.section
        } action: { _, isAtBottom in
            isPinnedToLatest = isAtBottom
            if isAtBottom { hasUnseenLines = false }
        }
        .onChange(of: model.lines) {
            if isPinnedToLatest {
                withAnimation(fluid) { scroll.scrollTo(edge: .bottom) }
            } else {
                hasUnseenLines = true
            }
        }
        .mask {
            // Content dissolves into the orb above and the composer below instead of being cut by either. The
            // fades are as deep as the content's own padding, so nothing at rest ever sits inside them; the one
            // under the orb is deeper, so a bubble scrolling up fades out whole instead of leaving its edge.
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: Spacing.section)
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: Spacing.l)
            }
        }
        .overlay(alignment: .bottom) {
            if hasUnseenLines {
                Button {
                    withAnimation(fluid) { scroll.scrollTo(edge: .bottom) }
                } label: {
                    Label("Latest", systemImage: "arrow.down")
                        .textStyle(.telemetry)
                        .foregroundStyle(Color.rm.textPrimary)
                        .padding(.horizontal, Spacing.l)
                        .frame(minHeight: Metrics.minHitTarget)
                        .glassCapsule(interactive: true)
                }
                .buttonStyle(.plain)
                .padding(.bottom, Spacing.s)
                .transition(.scale(scale: 0.9).combined(with: .opacity))
                .accessibilityLabel("Show the latest message")
            }
        }
        .animation(fluid, value: hasUnseenLines)
    }

    /// The person's words while they are still being recognised.
    private func isPartial(_ line: TranscriptLine) -> Bool {
        line.speaker == .person && line.id == model.lines.last?.id && model.state == .listening
    }

    private var introCard: some View {
        GlassCard(padding: Spacing.xl) {
            VStack(alignment: .leading, spacing: Spacing.l) {
                VStack(alignment: .leading, spacing: Spacing.s) {
                    Text("Talk it through")
                        .textStyle(.sectionTitle)
                        .foregroundStyle(Color.rm.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                    Text("Tap the orb and say what's happening. The assistant helps you stay calm and think through first steps, one question at a time.")
                        .textStyle(.callout)
                        .foregroundStyle(Color.rm.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                fact("cross.case", "It's not a substitute for emergency services. If someone may be in danger, call \(emergencyNumber) first.")
                switch model.mode?.speechDestination {
                case .staysOnDevice:
                    fact("lock.fill", "Your words stay on this iPhone.")
                case .voiceProvider(let name):
                    fact("icloud.and.arrow.up", name.isEmpty
                        ? "Your voice is sent to RescueMate's voice service to answer you."
                        : "Your voice is sent to RescueMate's voice service, \(name), to answer you.")
                case nil:
                    EmptyView()
                }
            }
        }
    }

    private func fact(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.m) {
            Image(systemName: symbol)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color.rm.textTertiary)
                .frame(width: Metrics.iconMedium)
                .accessibilityHidden(true)
            Text(text)
                .textStyle(.footnote)
                .foregroundStyle(Color.rm.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func scriptedNote(_ reason: String) -> some View {
        GlassCard {
            HStack(alignment: .top, spacing: Spacing.m) {
                Image(systemName: "text.bubble")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Color.rm.textSecondary)
                    .frame(width: Metrics.iconLarge)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Text("Simple guidance")
                        .textStyle(.headline)
                        .foregroundStyle(Color.rm.textPrimary)
                    Text(reason)
                        .textStyle(.footnote)
                        .foregroundStyle(Color.rm.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Problems

    @ViewBuilder
    private func problemView(_ problem: AssistProblem) -> some View {
        if let fix = problem.fix {
            ReadinessRow(
                title: problem.title,
                detail: problem.detail,
                actionLabel: fix == .openSettings ? "Turn on" : "Try again",
                systemImage: problem.symbol
            ) {
                switch fix {
                case .openSettings:
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                case .retry:
                    Task { await model.start() }
                }
            }
        } else {
            GlassCard(edgeTint: Color.rm.amber) {
                HStack(alignment: .top, spacing: Spacing.m) {
                    Image(systemName: problem.symbol)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Color.rm.amber)
                        .frame(width: Metrics.iconLarge)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        Text(problem.title)
                            .textStyle(.headline)
                            .foregroundStyle(Color.rm.textPrimary)
                        Text(problem.detail)
                            .textStyle(.footnote)
                            .foregroundStyle(Color.rm.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    // MARK: Composer

    /// At accessibility sizes the talk control scrolls with the transcript, so while a conversation is on the
    /// field itself says what the assistant is doing and how to stop it.
    private var composerPrompt: String {
        guard isLargeText, model.isSessionOn else { return "Type instead" }
        return "\(stateWord). Tap stop to end"
    }

    private var canSend: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// A glass capsule: the text fallback, and one button that talks while the field is empty and sends once
    /// there is something to send. Only the send is pink.
    private var composer: some View {
        HStack(spacing: Spacing.s) {
            TextField("Message", text: $draft, prompt: Text(composerPrompt).foregroundStyle(Color.rm.textTertiary))
                .textStyle(.body)
                .foregroundStyle(Color.rm.textPrimary)
                .tint(Color.rm.pink)
                .focused($isComposing)
                .submitLabel(.send)
                .onSubmit(send)
                .accessibilityLabel("Message the assistant")
            Button {
                if canSend { send() } else { talk() }
            } label: {
                Image(systemName: canSend ? "arrow.up" : (model.isSessionOn ? "stop.fill" : "mic.fill"))
                    .font(.body.weight(.semibold))
                    // The glyph lives in a fixed 44 pt circle; past xxxLarge it would spill out of it.
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .foregroundStyle(Color.rm.textPrimary)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: Metrics.minHitTarget, height: Metrics.minHitTarget)
                    .background {
                        Circle().fill(canSend ? Color.rm.pinkAction : Color.rm.neutralSoft)
                    }
                    .overlay {
                        Circle().strokeBorder(canSend ? Color.clear : Color.rm.line, lineWidth: Stroke.hairline)
                    }
                    .contentShape(Circle())
            }
            .buttonStyle(PressableCardStyle())
            .accessibilityLabel(canSend ? "Send" : (model.isSessionOn ? "End the conversation" : "Talk"))
            .animation(Motion.resolved(Motion.press, reduceMotion: reduceMotion), value: canSend)
            .animation(Motion.resolved(Motion.press, reduceMotion: reduceMotion), value: model.isSessionOn)
        }
        .padding(.leading, Spacing.xl)
        .padding(.trailing, (Metrics.fieldHeight - Metrics.minHitTarget) / 2)
        .frame(minHeight: Metrics.fieldHeight)
        .glassCapsule(edgeTint: isComposing ? Color.rm.textPrimary : nil)
    }

    /// Starts or ends the spoken conversation, from the orb or the composer. Typing gives way to talking.
    private func talk() {
        isComposing = false
        Haptics.shared.selection()
        Task { await model.toggle() }
    }

    private func send() {
        guard canSend else { return }
        let text = draft
        draft = ""
        Task { await model.send(text) }
    }
}

/// Where the Eclipse draws the voice orb (`EclipseState.voice`, `EclipseGeometry.voice*`), in the coordinates of a
/// view that fills the safe area, measured against the full screen.
nonisolated private struct OrbFrame {
    let center: CGPoint
    let diameter: CGFloat

    init(_ proxy: GeometryProxy) {
        let insets = proxy.safeAreaInsets
        let screenHeight = proxy.size.height + insets.top + insets.bottom
        diameter = proxy.size.width * EclipseGeometry.voiceDiameterInWidth
        center = CGPoint(
            x: proxy.size.width * EclipseGeometry.voiceCenterX,
            y: screenHeight * EclipseGeometry.voiceCenterY - insets.top
        )
    }

    var captionY: CGFloat { center.y + diameter / 2 + Spacing.xxl }
}

/// Feeds the audio level to the Eclipse. Its own view, so 50 level updates a second redraw nothing else.
private struct VoiceEclipse: View {
    let model: AssistModel
    let isLargeText: Bool

    var body: some View {
        Color.clear.eclipse(isLargeText ? .ambient : .voice(level: model.level))
    }
}

/// The tap target over the orb: a microphone at rest, a spinner while starting or thinking, and level bars that
/// move with the voice while listening (white) or speaking (`ice`).
private struct OrbControl: View {
    let model: AssistModel
    let isThinking: Bool
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Glyph { case microphone, working, bars }

    private var glyph: Glyph {
        switch model.state {
        case .idle: .microphone
        case .connecting: .working
        case .listening, .speaking: .bars
        }
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                switch glyph {
                case .microphone:
                    Image(systemName: "mic.fill")
                        .font(.title.weight(.semibold))
                        .foregroundStyle(Color.rm.textPrimary)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                case .working:
                    ProgressView()
                        .controlSize(.large)
                        .tint(Color.rm.textPrimary)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                case .bars:
                    LevelBars(level: model.level, color: model.state == .speaking ? Color.rm.ice : Color.rm.textPrimary)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Circle())
        }
        .buttonStyle(OrbPressStyle())
        .animation(Motion.resolved(Motion.fluid, reduceMotion: reduceMotion), value: glyph)
        .accessibilityLabel("Assistant")
        .accessibilityValue(accessibilityValue)
        .accessibilityHint(model.isSessionOn ? "Double-tap to end the conversation" : "Double-tap to start talking")
    }

    private var accessibilityValue: String {
        switch model.state {
        case .idle: "Not listening"
        case .connecting: isThinking ? "Thinking" : "Starting"
        case .listening: "Listening"
        case .speaking: "Speaking"
        }
    }
}

private struct OrbPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? Motion.pressScale : 1)
            .opacity(configuration.isPressed ? Metrics.pressedOpacity : 1)
            .animation(Motion.resolved(Motion.press, reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

/// Five bars whose heights follow the live level; at silence they rest as dots.
private struct LevelBars: View {
    let level: Double
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let weights: [Double] = [0.42, 0.78, 1, 0.78, 0.42]

    var body: some View {
        HStack(spacing: Spacing.xs) {
            ForEach(Self.weights.indices, id: \.self) { index in
                Capsule()
                    .fill(color)
                    .frame(width: Spacing.xs, height: height(Self.weights[index]))
            }
        }
        .frame(height: Metrics.minHitTarget)
        .animation(reduceMotion ? nil : Motion.press, value: level)
        .accessibilityHidden(true)
    }

    private func height(_ weight: Double) -> CGFloat {
        Spacing.xs + (Metrics.minHitTarget - Spacing.xs) * min(max(level, 0), 1) * weight
    }
}

/// Minutes and seconds since the conversation began, ticking with a numeric transition.
private struct SessionClock: View {
    let start: Date

    var body: some View {
        TimelineView(.periodic(from: start, by: 1)) { context in
            let seconds = max(0, Int(context.date.timeIntervalSince(start)))
            Text(verbatim: String(format: "%02d:%02d", seconds / 60, seconds % 60))
                .textStyle(.telemetryLarge)
                .monospacedDigit()
                .foregroundStyle(Color.rm.textTertiary)
                .contentTransition(.numericText(countsDown: false))
                .animation(Motion.fluid, value: seconds)
                .accessibilityLabel("Conversation time \(seconds / 60) minutes \(seconds % 60) seconds")
        }
    }
}

/// One line of the conversation as a bubble: the person's on the right, flat; the assistant's on the left in glass,
/// under its label in `ice`. The far side keeps a margin so the two read apart; at accessibility sizes it narrows
/// so long words still fit.
private struct TranscriptRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let line: TranscriptLine
    let isPartial: Bool

    private var isAssistant: Bool { line.speaker == .assistant }
    private var margin: CGFloat { dynamicTypeSize.isAccessibilitySize ? Spacing.xl : Spacing.hero }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Radius.card, style: .continuous) }

    var body: some View {
        HStack(spacing: 0) {
            if isAssistant {
                assistantBubble
                Spacer(minLength: margin)
            } else {
                Spacer(minLength: margin)
                personBubble
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(isAssistant ? "Assistant" : "You"): \(line.text)")
        .accessibilityValue(isPartial ? "Still listening" : "")
    }

    private var words: some View {
        Text(line.text)
            .textStyle(.body)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var assistantBubble: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            TelemetryLabel("Assistant", color: Color.rm.ice, systemImage: "waveform")
            words.foregroundStyle(Color.rm.textPrimary)
        }
        .padding(Spacing.l)
        // Flat, not glass: glass inside the transcript's fade mask rendered the newest reply nearly invisible
        // mid-entrance. Ink sets the assistant apart from the person's lighter bubble.
        .background(Color.rm.ink, in: shape)
        .overlay(shape.strokeBorder(Color.rm.lineStrong, lineWidth: Stroke.hairline))
    }

    /// The person's words, at full contrast.
    private var personBubble: some View {
        words
            // Full contrast always: the model can't tell a finished sentence from one still being heard, and
            // dimming a finished one made it hard to read. VoiceOver still says "Still listening".
            .foregroundStyle(Color.rm.textPrimary)
            .padding(.horizontal, Spacing.l)
            .padding(.vertical, Spacing.m)
            .background(Color.rm.neutralSoft, in: shape)
            .overlay(shape.strokeBorder(Color.rm.line, lineWidth: Stroke.hairline))
    }
}
