import SwiftUI
import UIKit

extension AppModel {
    /// Protection is on, but something it depends on is missing or broken. Guard's status and setup's
    /// last screen both use this, so setup never promises more than Guard then shows.
    var needsAttention: Bool {
        !readiness.isEmpty || storageProblem != nil
    }

    /// Does what a readiness item's fix says. Guard's readiness rows and setup's last screen both call it,
    /// so a fix behaves the same wherever it is offered.
    func performReadinessFix(_ fix: ReadinessItem.Fix, openURL: OpenURLAction) async {
        Haptics.shared.selection()
        switch fix {
        case .addContact:
            selectedTab = .circle
        case .connectSensor:
            selectedTab = .you
        case .openSettings:
            if let url = URL(string: UIApplication.openSettingsURLString) {
                openURL(url)
            }
        case .allow(let permission):
            let result = await env.permissions.request(permission)
            if result == .granted {
                Haptics.shared.contactReached()
            } else if result == .denied {
                Haptics.shared.error()
            }
            await sceneBecameActive()
        }
    }
}
