import GoogleSignIn
import SwiftUI

@main
struct RescueMateApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var eclipse = EclipseController()
    @State private var model: AppModel
    private let showsGallery: Bool

    init() {
        let launch = LaunchOptions(arguments: ProcessInfo.processInfo.arguments)
        let model = AppModel(env: launch.environment(), screen: launch.screen)
        _model = State(initialValue: model)
        AppDelegate.model = model
        showsGallery = launch.screen == .gallery
    }

    var body: some Scene {
        WindowGroup {
            RootView(showsGallery: showsGallery)
                .environment(model)
                .environment(eclipse)
                .preferredColorScheme(.dark)
                .onOpenURL { _ = GIDSignIn.sharedInstance.handle($0) }
        }
    }
}
