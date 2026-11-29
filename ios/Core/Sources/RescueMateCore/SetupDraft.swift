import Foundation

/// What setup's first two steps edit, compared field by field with the saved details it was filled from. A
/// field still equal to that baseline is untouched: it follows the saved details (the first sign-in's cloud
/// restore can land after setup appears) and is never written back over them.
public struct SetupDraft: Equatable, Sendable {
    public var name = ""
    public var birthDate: BirthDate?
    public var bloodType: BloodType?
    public var conditions: Set<String> = []
    public var allergies: Set<String> = []
    public var medications: Set<String> = []

    public init(name: String = "", birthDate: BirthDate? = nil, bloodType: BloodType? = nil,
                conditions: Set<String> = [], allergies: Set<String> = [], medications: Set<String> = []) {
        self.name = name
        self.birthDate = birthDate
        self.bloodType = bloodType
        self.conditions = conditions
        self.allergies = allergies
        self.medications = medications
    }

    /// This draft with every field untouched since `baseline` taken from `saved` (all of them when `nil`).
    public func adopting(_ saved: SetupDraft, since baseline: SetupDraft?) -> SetupDraft {
        guard let baseline else { return saved }
        var next = self
        if name == baseline.name { next.name = saved.name }
        if birthDate == baseline.birthDate { next.birthDate = saved.birthDate }
        if bloodType == baseline.bloodType { next.bloodType = saved.bloodType }
        if conditions == baseline.conditions { next.conditions = saved.conditions }
        if allergies == baseline.allergies { next.allergies = saved.allergies }
        if medications == baseline.medications { next.medications = saved.medications }
        return next
    }

    /// The person changed the name, birth date or blood type since `baseline`.
    public func changesYou(since baseline: SetupDraft?) -> Bool {
        name != baseline?.name || birthDate != baseline?.birthDate || bloodType != baseline?.bloodType
    }

    /// The person changed a condition, allergy or medication since `baseline`.
    public func changesMedical(since baseline: SetupDraft?) -> Bool {
        conditions != baseline?.conditions || allergies != baseline?.allergies || medications != baseline?.medications
    }
}
