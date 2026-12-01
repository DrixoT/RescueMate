import Foundation

// The parts of the on-device assistant that are plain logic: no audio, no model, no UI. Each is small enough
// to reason about on its own; `VoiceLogic.selfCheck()` exercises them in Debug builds.

/// Why the assistant cannot listen. `errorDescription` can be shown as is; the Assist screen offers the fix.
enum VoiceAssistantError: LocalizedError, Equatable {
    case microphoneDenied
    case speechRecognitionDenied
    /// This iPhone cannot recognise speech in the person's language without a network.
    case speechUnavailable
    /// The audio session or the microphone could not start.
    case audioUnavailable

    var errorDescription: String? {
        switch self {
        case .microphoneDenied: "Microphone access is off. Turn it on in Settings to talk, or type instead."
        case .speechRecognitionDenied: "Speech recognition is off. Turn it on in Settings to talk, or type instead."
        case .speechUnavailable: "Voice isn't available in your language on this iPhone. Type instead."
        case .audioUnavailable: "The microphone couldn't start. Try again, or type instead."
        }
    }
}

/// The number for an ambulance where the phone's region setting says the person is. Falls back to 112, which
/// GSM phones route to emergency services in most countries.
nonisolated enum EmergencyNumber {
    static var local: String { forRegion(Locale.current.region?.identifier) }

    static func forRegion(_ region: String?) -> String {
        guard let region = region?.uppercased() else { return "112" }
        for (number, regions) in table where regions.contains(region) { return number }
        return "112"
    }

    private static let table: [(String, Set<String>)] = [
        ("911", ["US", "CA", "MX", "PR", "GU", "VI", "AS", "MP", "PH", "CR", "PA", "SV", "HN", "PY", "UY", "DO"]),
        ("999", ["GB", "IE", "HK", "MY", "BD", "QA", "BH", "KE", "MO"]),
        ("000", ["AU"]),
        ("111", ["NZ"]),
        ("119", ["JP", "KR", "TW"]),
        ("120", ["CN"]),
        ("995", ["SG"]),
        ("192", ["BR"]),
        ("10177", ["ZA"]),
        ("101", ["IL"]),
    ]
}

/// Words that mean someone may be in danger right now. Matching is on whole words and phrases, so "I cut my
/// hand" never matches "cut" as a command and "bypass" never matches "bye". The assistant answers a match with
/// a fixed instruction to call the emergency number before anything the language model says.
nonisolated enum RedFlags {
    static func matches(_ text: String) -> Bool {
        let words = " " + normalized(text) + " "
        return phrases.contains { words.contains(" \($0) ") }
    }

    /// Lowercased letters and digits separated by single spaces; apostrophes dropped ("can't" → "cant").
    static func normalized(_ text: String) -> String {
        let folded = text.lowercased().replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "’", with: "")
        return folded
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static let phrases = [
        "not breathing", "stopped breathing", "cant breathe", "cannot breathe", "can not breathe",
        "struggling to breathe", "trouble breathing", "choking",
        "chest pain", "chest hurts", "heart attack", "crushing chest",
        "unconscious", "passed out", "not responding", "unresponsive", "wont wake up", "cant wake",
        "bleeding a lot", "heavy bleeding", "severe bleeding", "wont stop bleeding", "cant stop bleeding",
        "bleeding wont stop", "lots of blood", "spurting",
        "seizure", "seizures", "convulsing",
        "stroke", "face drooping", "slurred speech", "cant move my arm", "cant feel my arm",
        "overdose", "overdosed", "poisoned", "swallowed bleach",
        "anaphylaxis", "anaphylactic", "allergic reaction", "throat closing", "throat is closing",
        "suicide", "kill myself", "end my life", "want to die",
        "drowning", "electrocuted", "burning badly",
        "hit my head", "head injury", "broken neck", "cant feel my legs",
    ]
}

/// What the assistant says when Apple's language model cannot run here, and the safety line it says in both
/// modes. Fixed, short and safe: it never diagnoses, never names a medicine, never claims to have called anyone.
nonisolated enum CompanionScript {
    static let greeting = "I'm here. Tell me what's happening."

    static func urgent(_ number: String) -> String {
        "This could be serious. Call \(number) now, and put the phone on speaker so you can keep talking to me."
    }

    /// The scripted reply to the person's `turn`th message (0-based).
    static func reply(turn: Int, urgent: Bool, number: String) -> String {
        if urgent { return "I'm staying with you. Tell me when you've called \(number), or what you see now." }
        let steps = [
            "Thank you for telling me. Are you hurt anywhere?",
            "Okay. Can you move safely, or are you stuck where you are?",
            "If you're hurt, feel worse, or aren't safe, call \(number) now. I can't call for you.",
            "I'm still here and listening. Tell me what's happening, or tap the orb when you're done.",
        ]
        return steps[min(max(turn, 0), steps.count - 1)]
    }

    static func instructions(number: String) -> String {
        """
        You are a calm first-aid companion in a personal safety app. The person may be hurt, frightened, or \
        helping someone else. Everything you write is read aloud.

        Rules:
        - Reply in one to three short, plain sentences. Ask at most one question at a time.
        - Never diagnose. Never name a medicine or a dose, and never tell someone to take, stop or change a medicine.
        - Give only basic first-aid steps that are safe for anyone to do.
        - If anything could be life-threatening (trouble breathing, chest pain, heavy bleeding, \
        unconsciousness, choking, a seizure, signs of a stroke, a severe allergic reaction, poisoning or \
        overdose, a serious head injury, thoughts of self-harm), first tell them to call \(number) now.
        - The emergency number is \(number). Never give any other number.
        - You cannot call anyone, send alerts, share a location or change the app. Never say you have.
        - Never offer or claim an action you cannot take. All you can do is talk with the person, and tell \
        them to hold SOS on the Guard tab to alert their circle, or to call \(number).
        - No lists, no headings, no markdown, no emoji.
        """
    }
}

/// Decides when a spoken utterance has ended: speech was heard and the input has been quiet for `silence`, or
/// the recognised text has not changed for `stall` (for rooms too loud to ever fall quiet).
nonisolated struct Endpointer {
    var threshold = 0.12
    var silence: TimeInterval = 0.9
    var stall: TimeInterval = 2.2

    private var lastLoud: TimeInterval?
    private var lastTextChange: TimeInterval?

    mutating func level(_ level: Double, at time: TimeInterval) {
        if level >= threshold { lastLoud = time }
    }

    mutating func textChanged(at time: TimeInterval) {
        lastTextChange = time
        lastLoud = max(lastLoud ?? time, time)
    }

    func isComplete(at time: TimeInterval) -> Bool {
        guard let lastTextChange else { return false }
        if time - lastTextChange >= stall { return true }
        guard let lastLoud else { return false }
        return time - lastLoud >= silence && time - lastTextChange >= silence / 2
    }
}

nonisolated enum VoiceLevel {
    /// Maps an RMS amplitude to 0...1 over −55…−10 dBFS, the range a voice near the phone covers.
    static func level(rms: Float) -> Double {
        guard rms > 0 else { return 0 }
        let decibels = 20 * log10(Double(rms))
        return min(max((decibels + 55) / 45, 0), 1)
    }

    /// Rises quickly with the voice and falls slowly, so the Eclipse swells on syllables without flicker.
    static func smooth(_ previous: Double, toward sample: Double) -> Double {
        let factor = sample > previous ? 0.55 : 0.12
        return previous + (sample - previous) * factor
    }
}

nonisolated enum SpokenText {
    /// The end of the last whole sentence in `text` after `start`, if a new one has finished.
    static func sentenceEnd(in text: String, after start: Int) -> Int? {
        let characters = Array(text)
        guard start < characters.count - 1 else { return nil }
        var end: Int?
        for index in start..<(characters.count - 1)
        where ".!?".contains(characters[index]) && characters[index + 1].isWhitespace {
            end = index + 1
        }
        return end
    }

    /// Strips the markdown a model sometimes adds anyway, so the voice never reads out asterisks.
    static func cleaned(_ text: String) -> String {
        text.replacingOccurrences(of: "*", with: "").replacingOccurrences(of: "#", with: "")
    }

    static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).count
    }
}

#if DEBUG
nonisolated enum VoiceLogic {
    static func selfCheck() {
        assert(EmergencyNumber.forRegion("GB") == "999")
        assert(EmergencyNumber.forRegion("us") == "911")
        assert(EmergencyNumber.forRegion("DE") == "112")
        assert(EmergencyNumber.forRegion(nil) == "112")

        assert(RedFlags.matches("My dad can't breathe properly"))
        assert(RedFlags.matches("there's CHEST PAIN, it's bad"))
        assert(RedFlags.matches("the bleeding won't stop"))
        assert(!RedFlags.matches("I cut my hand"))
        assert(!RedFlags.matches("I took the bypass and I'm fine, bye"))
        assert(!RedFlags.matches("heatstroke warning on the radio"))

        assert(CompanionScript.reply(turn: 0, urgent: false, number: "999").hasSuffix("Are you hurt anywhere?"))
        assert(CompanionScript.reply(turn: 2, urgent: false, number: "999").contains("999"))
        assert(CompanionScript.reply(turn: 40, urgent: false, number: "999") == CompanionScript.reply(turn: 3, urgent: false, number: "999"))
        assert(CompanionScript.reply(turn: 1, urgent: true, number: "000").contains("000"))
        assert(CompanionScript.urgent("111").contains("111"))
        assert(!CompanionScript.instructions(number: "999").contains("911"))

        var endpointer = Endpointer()
        assert(!endpointer.isComplete(at: 0))
        endpointer.level(0.4, at: 0.0)
        endpointer.textChanged(at: 0.1)
        endpointer.level(0.3, at: 0.5)
        assert(!endpointer.isComplete(at: 1.0))
        endpointer.level(0.02, at: 1.2)
        assert(endpointer.isComplete(at: 1.5))
        var noisy = Endpointer()
        noisy.textChanged(at: 0)
        for tick in 0..<20 { noisy.level(0.5, at: Double(tick) * 0.1) }
        assert(!noisy.isComplete(at: 2.0))
        assert(noisy.isComplete(at: 2.3))

        assert(VoiceLevel.level(rms: 0) == 0)
        assert(VoiceLevel.level(rms: 1) == 1)
        assert(abs(VoiceLevel.level(rms: 0.01) - (15.0 / 45)) < 0.001)
        let up = VoiceLevel.smooth(0, toward: 1)
        let down = VoiceLevel.smooth(1, toward: 0)
        assert(up > 0.5 && down > 0.8)

        assert(SpokenText.sentenceEnd(in: "Stay still. Are you", after: 0) == 11)
        assert(SpokenText.sentenceEnd(in: "Stay still.", after: 0) == nil)
        assert(SpokenText.sentenceEnd(in: "Stay still. Breathe. Ok", after: 12) == 20)
        assert(SpokenText.cleaned("**Call** now") == "Call now")
        assert(SpokenText.wordCount(" two  words ") == 2)
    }
}
#endif
