import CoreImage.CIFilterBuiltins
import Foundation
import RescueMateCore
import UIKit

/// What a RescueMate code carries: a name and a phone number, nothing else. Plain JSON rather than a URL,
/// so a camera or scanner shows it as text and never opens or runs anything.
struct ContactCode: Codable, Equatable {
    private var rescuemate = 1
    var name: String
    var phone: String

    init(name: String, phone: String) {
        self.name = name
        self.phone = phone
    }

    var payload: String {
        let data = (try? JSONEncoder().encode(self)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// Reads a scanned string, validating it like anything typed by hand. `nil` for anything else.
    init?(scanned text: String) {
        // A real code is well under 300 bytes; anything far larger is not ours.
        guard text.utf8.count <= 1_024,
              let decoded = try? JSONDecoder().decode(ContactCode.self, from: Data(text.utf8)),
              decoded.rescuemate == 1,
              let name = try? Validation.name(decoded.name.replacingOccurrences(of: "\n", with: " ")),
              let phone = try? Validation.phone(decoded.phone) else { return nil }
        self.init(name: name, phone: phone)
    }

    /// A crisp QR image (error correction M, scaled without smoothing).
    func image(scale: CGFloat) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(payload.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: scale, y: scale)),
              let cgImage = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}
