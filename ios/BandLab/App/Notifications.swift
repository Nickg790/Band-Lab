import Foundation
import UserNotifications

/// Local notifications (bedtime check, app expiry…). They are scheduled with the system, so they arrive whether the
/// app is in the foreground, in the background or not running at all. Safe to call from any thread.
enum Notifier {
    private static let presenter = ForegroundPresenter()

    /// Asks for permission the first time (alert, sound, badge). Later launches only re-attach the foreground presenter.
    static func requestPermission() {
        let center = UNUserNotificationCenter.current()
        center.delegate = presenter
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
                guard granted else { return }
                // Anything scheduled before permission was granted was dropped: schedule it again now.
                DispatchQueue.main.async {
                    BedtimeCheck.shared.refresh()
                    AppExpiry.scheduleReminders()
                }
            }
        }
    }

    /// Schedules (or replaces) the notification `id` for `date`. Dates in the past are ignored.
    static func schedule(id: String, title: String, body: String, at date: Date) {
        guard date > Date() else { return }
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        add(id: id, title: title, body: body, trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false))
    }

    /// Shows a notification right now (replacing an earlier one with the same `id`).
    static func post(id: String, title: String, body: String) {
        add(id: id, title: title, body: body, trigger: nil)
    }

    /// Removes pending (not yet shown) notifications with these identifiers.
    static func cancel(_ ids: [String]) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
    }

    private static func add(id: String, title: String, body: String, trigger: UNNotificationTrigger?) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: trigger)) { _ in }
    }
}

/// Shows our notifications as banners even while Band Lab is open.
private final class ForegroundPresenter: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }
}
