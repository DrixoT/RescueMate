import SwiftUI

enum MainTab: Hashable {
    case `guard`, circle, assist, you
}

enum GuardRoute: Hashable {
    case liveLocation
    case sensor
}

/// The four tabs, each with its own navigation stack. Stacks are see-through so the Eclipse shows.
struct MainTabs: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.selectedTab) {
            Tab("Guard", systemImage: "shield", value: MainTab.guard) {
                NavigationStack(path: $model.guardPath) {
                    GuardView()
                        .navigationDestination(for: GuardRoute.self) { route in
                            switch route {
                            case .liveLocation: LiveLocationView().clearNavigationBackground()
                            case .sensor: SensorView().clearNavigationBackground()
                            }
                        }
                        .clearNavigationBackground()
                }
            }
            Tab("Circle", systemImage: "person.2", value: MainTab.circle) {
                NavigationStack { CircleView().clearNavigationBackground() }
            }
            Tab("Assist", systemImage: "waveform", value: MainTab.assist) {
                NavigationStack { AssistView().clearNavigationBackground() }
            }
            Tab("You", systemImage: "person.crop.circle", value: MainTab.you) {
                NavigationStack { YouView().clearNavigationBackground() }
            }
        }
        // The selected tab is the one pink thing in the glass bar.
        .tint(Color.rm.pink)
    }
}

private extension View {
    func clearNavigationBackground() -> some View {
        containerBackground(.clear, for: .navigation)
            .background(ClearHostBackground())
    }
}
