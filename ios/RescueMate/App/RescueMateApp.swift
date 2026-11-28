import SwiftUI

@main
struct RescueMateApp: App {
    @State private var eclipse = EclipseController()

    var body: some Scene {
        WindowGroup {
            ZStack {
                EclipseBackground()
                Text("RescueMate")
                    .foregroundStyle(.white)
            }
            .environment(eclipse)
            .preferredColorScheme(.dark)
        }
    }
}
