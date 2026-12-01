import Foundation
import Testing
@testable import RescueMate

@Test func eclipsePulseCounts() {
    let controller = EclipseController()
    controller.pulse()
    #expect(controller.pulseCount == 1)
}

/// Scanning a RescueMate code is the only way to link a contact; without this key the scanner says the camera is
/// unavailable in every build.
@Test func theAppDeclaresEveryPurposeStringItsFeaturesCheckFor() {
    for key in ["NSCameraUsageDescription", "NSContactsUsageDescription", "NSMicrophoneUsageDescription",
                "NSLocationWhenInUseUsageDescription", "NSMotionUsageDescription", "NSBluetoothAlwaysUsageDescription"] {
        let value = Bundle.main.object(forInfoDictionaryKey: key) as? String
        #expect(value?.isEmpty == false, "\(key)")
    }
}
