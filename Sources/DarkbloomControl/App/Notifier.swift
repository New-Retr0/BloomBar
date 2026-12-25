import Foundation
import UserNotifications

/// Local notifications for "your provider needs you". Only works from a real
/// `.app` bundle (UserNotifications traps without one), and every failure is
/// silent — a missing permission must never affect serving.
final class Notifier {
    private var requested = false
    private var available: Bool { Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil }

    func post(title: String, body: String) {
        guard available else { return }
        let center = UNUserNotificationCenter.current()
        if !requested {
            requested = true
            center.requestAuthorization(options: [.alert]) { _, _ in }
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        center.add(UNNotificationRequest(identifier: "darkbloom.health", content: content, trigger: nil))
    }
}
