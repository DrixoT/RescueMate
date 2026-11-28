import Testing
@testable import RescueMate

@Test func eclipsePulseCounts() {
    let controller = EclipseController()
    controller.pulse()
    #expect(controller.pulseCount == 1)
}
