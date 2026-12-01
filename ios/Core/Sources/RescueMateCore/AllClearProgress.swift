/// Provider progress for one all-clear text. `sent` means the carrier accepted it.
public struct AllClearReceipt: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case sending
        case sent
        case failed(reason: String)
    }

    public let contactID: String
    public let state: State
    /// The matched contact, including their phone for a direct follow-up.
    public let contact: EmergencyContact?

    public init(contactID: String, state: State, contact: EmergencyContact? = nil) {
        self.contactID = contactID
        self.state = state
        self.contact = contact
    }
}

public struct AllClearProgress: Equatable, Sendable {
    public let receipts: [AllClearReceipt]
    /// The worker creates each text separately. An eligible recipient may still be awaiting an attempt.
    public let awaitsRecipients: Bool
    /// The attempts are known and no alert had reached anyone, so the worker has nobody to text.
    public let hadNobodyToTell: Bool

    public init(receipts: [AllClearReceipt]) {
        self.receipts = receipts
        awaitsRecipients = false
        hadNobodyToTell = false
    }

    /// `attemptsLoaded` is false until the attempts have been read once: an empty list then proves nothing.
    public init(armedPhones: [String], circle: [EmergencyContact], attempts: [RemoteAttempt],
                attemptsLoaded: Bool = true) {
        receipts = Self.receipts(armedPhones: armedPhones, circle: circle, attempts: attempts)
        let started = Set(attempts.lazy.filter(Self.isAllClearText).map(\.contactIndex))
        awaitsRecipients = attempts.contains {
            $0.purpose == "alert" && $0.status != "failed" &&
                armedPhones.indices.contains($0.contactIndex) && !started.contains($0.contactIndex)
        }
        hadNobodyToTell = attemptsLoaded && receipts.isEmpty && !awaitsRecipients
    }

    /// All-clear texts only, in the order of the armed contacts.
    public static func receipts(armedPhones: [String], circle: [EmergencyContact],
                                attempts: [RemoteAttempt]) -> [AllClearReceipt] {
        let texts = attempts.filter(isAllClearText)
        return armedPhones.enumerated().compactMap { index, phone in
            guard let text = texts.first(where: { $0.contactIndex == index }) else { return nil }
            let state: AllClearReceipt.State
            switch text.status {
            case "queued": state = .sending
            case "texted", "delivered": state = .sent
            case "failed": state = .failed(reason: text.failureReason ?? "Couldn't send the text.")
            default: return nil
            }
            let contact = circle.first { $0.phone == phone }
            return AllClearReceipt(contactID: contact?.id ?? "armed-\(index)", state: state, contact: contact)
        }
    }

    private static func isAllClearText(_ attempt: RemoteAttempt) -> Bool {
        attempt.purpose == "allClear" && attempt.channel == "sms"
    }
}
