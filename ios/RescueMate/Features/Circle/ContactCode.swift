import CoreImage.CIFilterBuiltins
import Foundation
import RescueMateCore
import UIKit

/// A name, phone number and, when signed in, a RescueMate account ID. Encoded as plain JSON so a
/// camera or scanner reads it as text.
struct ContactCode: Codable, Equatable {
    private var rescuemate = 1
    var name: String
    var phone: String
    var uid: String?

    private enum CodingKeys: String, CodingKey { case rescuemate, name, phone, uid }

    init(name: String, phone: String, uid: String? = nil) {
        self.name = name
        self.phone = phone
        self.uid = uid.flatMap { ArmPayload.Contact.acceptsUID($0) ? $0 : nil }
    }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        self.init(name: try fields.decode(String.self, forKey: .name),
                  phone: try fields.decode(String.self, forKey: .phone),
                  uid: try? fields.decode(String.self, forKey: .uid))
        rescuemate = try fields.decode(Int.self, forKey: .rescuemate)
    }

    var payload: String {
        let data = (try? JSONEncoder().encode(self)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// Reads a scanned string, validating it like anything typed by hand. `nil` for anything else.
    init?(scanned text: String) {
        // Bound the amount of data read from a scanned string.
        guard text.utf8.count <= 1_024,
              let decoded = try? JSONDecoder().decode(ContactCode.self, from: Data(text.utf8)),
              decoded.rescuemate == 1,
              let name = try? Validation.name(decoded.name.replacingOccurrences(of: "\n", with: " ")),
              let phone = try? Validation.phone(decoded.phone) else { return nil }
        self = decoded
        self.name = name
        self.phone = phone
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
