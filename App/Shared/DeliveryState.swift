import SwiftUI
import UIKit

/// What stands between a notification switch and an actual notification.
struct DeliveryState: Equatable {
    var notificationsDenied = false
    var systemRefreshOff = false

    static func current() async -> DeliveryState {
        DeliveryState(notificationsDenied: await Notifier.isDenied(),
                      systemRefreshOff: UIApplication.shared.backgroundRefreshStatus != .available)
    }
}

/// Rows for a list section that name each obstacle and lead to the place that removes it.
struct DeliveryHints: View {
    let state: DeliveryState
    let appRefreshOn: Bool
    @Environment(\.openURL) private var openURL

    var body: some View {
        if state.notificationsDenied {
            TintedLabel(title: "Notifications for AroundPing are off.", symbol: "bell.slash", tint: Theme.warning)
            Button("Allow Notifications in Settings") { open(UIApplication.openNotificationSettingsURLString) }
        }
        if state.systemRefreshOff {
            TintedLabel(title: "Background App Refresh is off in iOS. Messages only arrive while AroundPing is open.",
                        symbol: "exclamationmark.triangle", tint: Theme.warning)
            Button("Open Settings") { open(UIApplication.openSettingsURLString) }
        } else if !appRefreshOn {
            TintedLabel(title: "Background refresh is off in AroundPing. Messages only arrive while the app is open.",
                        symbol: "exclamationmark.triangle", tint: Theme.warning)
        }
    }

    private func open(_ address: String) {
        if let url = URL(string: address) { openURL(url) }
    }
}
