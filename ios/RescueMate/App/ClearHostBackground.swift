import SwiftUI
import UIKit

/// UIKit gives the views that host a tab an opaque system background, which hides the Eclipse drawn
/// behind the tabs. This clears every ancestor view's background so the one Eclipse at the root shows.
struct ClearHostBackground: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView { Probe() }
    func updateUIView(_ view: UIView, context: Context) {}

    private final class Probe: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            var ancestor = superview
            while let view = ancestor, !(view is UIWindow) {
                view.backgroundColor = .clear
                ancestor = view.superview
            }
        }
    }
}
