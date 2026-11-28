import Foundation

/// The number to call for an ambulance where the user is. Android hard-codes 911 (assistant V7).
///
/// Where police and ambulance have separate numbers, this is the medical one. Unknown regions get 112:
/// 3GPP TS 22.101 makes every GSM/UMTS/LTE phone treat 112 and 911 as emergency numbers, and networks route
/// them to the local service. This covers the EU and EEA, Switzerland, India (ERSS 112) and most other
/// countries.
// ponytail: keyed by the region in Settings, not where the phone is; a roaming traveller still gets 112.
public enum EmergencyNumber {
    public static let fallback = "112"

    private static let numbers: [String: String] = {
        var table: [String: String] = [:]
        let groups: [String: [String]] = [
            // North American Numbering Plan countries and territories, and others that adopted 911.
            "911": ["US", "CA", "MX", "PR", "GU", "VI", "AS", "MP", "CR", "PA", "SV", "HN", "DO", "PH", "UY", "PY",
                    "EC", "JO"],
            "999": ["GB", "HK", "MY", "BD", "QA", "BH"],
            "000": ["AU"],
            "111": ["NZ"],
            "119": ["JP", "KR", "TW"],   // fire and ambulance
            "120": ["CN"],               // ambulance
            "995": ["SG"],               // ambulance
            "101": ["IL"],               // Magen David Adom
            "998": ["AE"],               // ambulance
            "997": ["SA"],               // ambulance
            "192": ["BR"],               // SAMU
            "131": ["CL"],               // SAMU
            "123": ["CO"],
            "1669": ["TH"],              // emergency medical services
        ]
        for (number, regions) in groups {
            for region in regions { table[region] = number }
        }
        return table
    }()

    /// `region` is an ISO 3166-1 alpha-2 code such as "GB"; case does not matter. `nil` or unknown is 112.
    public static func forRegion(_ region: String?) -> String {
        guard let region else { return fallback }
        return numbers[region.uppercased()] ?? fallback
    }
}
