import Foundation

/// What is wrong with a value the user typed, in words the screen can show as is.
public enum ValidationError: Error, Equatable, Sendable {
    case empty(String)
    case tooLong(String)
    case invalid(String)

    public var message: String {
        switch self {
        case .empty(let m), .tooLong(let m), .invalid(let m): m
        }
    }
}

/// Input checks ported from Android `ValidationUtils.kt`. Dropped on purpose: the Latin-letters-only name
/// rule (it rejects "José" and "李明"), the 18+ age gate and the password composition rules (Android V9 / V6),
/// and the "10 digits means +1" phone rewrite (Android contacts V7).
public enum Validation {
    /// A person's name, trimmed. 1 to 100 characters (Android `validateFullName` max 100).
    public static func name(_ raw: String) throws(ValidationError) -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw .empty("Enter a name.") }
        guard name.count <= 100 else { throw .tooLong("Use 100 characters or fewer.") }
        return name
    }

    /// A phone number in E.164 (`+` and 7 to 15 digits, first digit not 0; ITU-T E.164 and Android's
    /// `^\+?[1-9]\d{1,14}$`, with a 7-digit floor so fragments are not accepted).
    ///
    /// Accepts spaces, dashes, dots and brackets, and the `00` international prefix. A number without a
    /// country code needs `defaultCallingCode` (digits only, such as "44"); one leading trunk 0 is dropped,
    /// except for Italy where the 0 is part of the number. Without a calling code such a number is rejected
    /// rather than guessed.
    // ponytail: national numbers only handle the trunk-0 rule; full libphonenumber parsing needs a dependency.
    public static func phone(_ raw: String, defaultCallingCode: String? = nil) throws(ValidationError) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw .empty("Enter a phone number.") }
        let allowed = CharacterSet(charactersIn: "0123456789+ -.()\u{00A0}")
        guard trimmed.unicodeScalars.allSatisfy(allowed.contains) else {
            throw .invalid("Use digits only, starting with + and the country code.")
        }
        let hasPlus = trimmed.hasPrefix("+")
        guard !trimmed.dropFirst().contains("+") else { throw .invalid("Use one + at the start.") }
        var digits = trimmed.filter(\.isNumber)

        if hasPlus {
            // Already international.
        } else if digits.hasPrefix("00") {
            digits.removeFirst(2)
        } else if let code = defaultCallingCode, !code.isEmpty, code.allSatisfy(\.isNumber) {
            if code != "39", digits.hasPrefix("0") { digits.removeFirst() }
            if !(code == "1" && digits.count == 11 && digits.hasPrefix("1")) { digits = code + digits }
        } else {
            throw .invalid("Add the country code, starting with +.")
        }

        guard let first = digits.first, first != "0", (7...15).contains(digits.count) else {
            throw .invalid("This doesn't look like a full phone number.")
        }
        if first == "1" { try northAmerican(digits) }
        return "+" + digits
    }

    /// The backend alerts only personal numbers it can dial, so a +1 number must have the plan's shape
    /// (1, a 3-digit area code and a 7-digit number, neither starting with 0 or 1) and must not be in an area
    /// code that is never a personal line: N11 service codes, the unassigned N00 codes (600 is Canadian and real), toll-free, premium,
    /// personal-communication (5XX), 456 international inbound, 700 carrier and 710 government codes, and the
    /// reserved 88X block. `functions/test/fixtures/phones.json` is checked against both sides.
    // ponytail: unassigned geographic area codes and every non-North American rule need number metadata
    // (libphonenumber); the backend's check stays the real gate, and per-contact failures cover the gap.
    private static func northAmerican(_ digits: String) throws(ValidationError) {
        let d = Array(digits.utf8).map { Int($0) - 48 }
        guard d.count == 11, d[1] >= 2, d[4] >= 2, !(d[2] == 1 && d[3] == 1) else {
            throw .invalid("This doesn't look like a full phone number.")
        }
        let area = String(digits.dropFirst().prefix(3))
        let tollFreeOrPremium: Set<String> = ["800", "833", "844", "855", "866", "877", "888", "900"]
        let notPersonal: Set<String> = ["200", "300", "400", "456", "500", "521", "522", "523", "524", "525", "526", "527", "528", "529",
                                        "533", "544", "566", "577", "588", "700", "710"]
        if tollFreeOrPremium.contains(area) {
            throw .invalid("Use a personal number. Toll-free and premium numbers can't get alerts.")
        }
        if notPersonal.contains(area) || area.hasPrefix("88") {
            throw .invalid("Use a personal mobile or landline number. This kind of number can't get alerts.")
        }
    }

    /// An optional email address, trimmed and lowercased. `nil` when empty. Max 100 (Android `validateEmail`).
    public static func email(_ raw: String) throws(ValidationError) -> String? {
        let email = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !email.isEmpty else { return nil }
        guard email.count <= 100 else { throw .tooLong("Use 100 characters or fewer.") }
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[1].contains("."), !parts[1].hasPrefix("."),
              !parts[1].hasSuffix("."), !email.contains(where: \.isWhitespace) else {
            throw .invalid("Enter an email address like name@example.com.")
        }
        return email
    }

    /// A new password: 8 to 128 characters (Android `validatePassword` lengths).
    public static func password(_ raw: String) throws(ValidationError) -> String {
        guard !raw.isEmpty else { throw .empty("Enter a password.") }
        guard raw.count >= 8 else { throw .invalid("Use at least 8 characters.") }
        guard raw.count <= 128 else { throw .tooLong("Use 128 characters or fewer.") }
        return raw
    }

    /// A date of birth: not in the future and not more than 150 years ago (Android `validateDateDDMMYYYY`).
    public static func dateOfBirth(_ date: BirthDate, today: BirthDate) throws(ValidationError) -> BirthDate {
        let key = { (d: BirthDate) in d.year * 10_000 + d.month * 100 + d.day }
        guard key(date) <= key(today) else { throw .invalid("Your date of birth can't be in the future.") }
        guard date.year >= today.year - 150 else { throw .invalid("Check the year of birth.") }
        return date
    }

    /// A resting heart rate the user enters, 30 to 250 bpm (Android `validateHeartRate`).
    public static func restingHeartRate(_ bpm: Int) throws(ValidationError) -> Int {
        guard (30...250).contains(bpm) else { throw .invalid("Enter a heart rate between 30 and 250.") }
        return bpm
    }
}
