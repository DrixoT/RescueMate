import SwiftUI

@main
struct RescueMateApp: App {
    @State private var eclipse = EclipseController()
    @State private var model: AppModel
    private let showsGallery: Bool

    init() {
        let launch = LaunchOptions(arguments: ProcessInfo.processInfo.arguments)
        _model = State(initialValue: AppModel(env: launch.environment(), screen: launch.screen))
        showsGallery = launch.screen == .gallery
    }

    var body: some Scene {
        WindowGroup {
            RootView(showsGallery: showsGallery)
                .environment(model)
                .environment(eclipse)
                .preferredColorScheme(.dark)
        }
    }
}
