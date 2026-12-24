import AroundPingCore
import Foundation
import UserNotifications

/// Local notifications. Nonisolated so the notification centre never crosses an actor boundary.
nonisolated enum Notifier {
    static func requestAuthorization() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    static func isDenied() async -> Bool {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }

    /// Posts one batch with a single sound; several new devices share one message.
    static func post(_ events: [NetworkEvent], devices: [Device], newDevices: Bool, presence: Bool) async {
        var messages: [(id: UUID, title: String, body: String)] = []

        // A device may have been deleted or marked as known since the event was recorded.
        let fresh = events.filter { event in
            event.kind == .newDevice && devices.contains { $0.id == event.deviceID && !$0.isKnown }
        }
        if newDevices, let first = fresh.first {
            let title = fresh.count == 1
                ? String(localized: "New Device on Your Network")
                : String(localized: "\(fresh.count) New Devices on Your Network")
            messages.append((first.id, title, fresh.map(\.deviceName).formatted(.list(type: .and))))
        }

        if presence {
            for event in events where notifies(event.deviceID, in: devices) {
                switch event.kind {
                case .cameOnline:
                    messages.append((event.id, String(localized: "Device Is Online"), event.deviceName))
                case .wentOffline:
                    messages.append((event.id, String(localized: "Device Went Offline"), event.deviceName))
                default:
                    break
                }
            }
        }

        for (index, message) in messages.enumerated() {
            let content = UNMutableNotificationContent()
            content.title = message.title
            content.body = message.body
            if index == 0 { content.sound = .default }
            let request = UNNotificationRequest(identifier: message.id.uuidString, content: content, trigger: nil)
            try? await UNUserNotificationCenter.current().add(request)
        }
    }

    private static func notifies(_ id: UUID, in devices: [Device]) -> Bool {
        devices.contains { $0.id == id && $0.notifiesOnPresence }
    }
}
