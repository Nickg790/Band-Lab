import Foundation
import UserNotifications

/// The Sunday-evening "Your weekly report is ready" reminder and the on/off settings for report notifications.
///
/// The reminder is one repeating calendar trigger (Sunday 18:00 local time), so once scheduled the system delivers it
/// every week even if the app isn't opened. `refresh()` is safe to call often: it only adds the request when it is
/// missing and removes it when the setting is off.
enum WeeklyReportNotifier {
    /// UserDefaults key for the weekly reminder. Missing = on.
    static let enabledKey = "weeklyReport.enabled"
    /// UserDefaults key for the morning summary notification (read by Reports/MorningSummary*). Missing = on.
    static let morningSummaryKey = MorningSummary.enabledKey     // one shared switch

    private static let requestID = "weeklyReport.sunday"

    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    /// Brings the scheduled reminder in line with the setting. Safe to call from any thread.
    static func refresh() {
        let center = UNUserNotificationCenter.current()
        guard isEnabled else {
            center.removePendingNotificationRequests(withIdentifiers: [requestID])
            return
        }
        center.getNotificationSettings { settings in
            // Without permission the request would be dropped; we try again the next time Trends opens.
            let allowed: [UNAuthorizationStatus] = [.authorized, .provisional, .ephemeral]
            guard allowed.contains(settings.authorizationStatus) else { return }
            center.getPendingNotificationRequests { pending in
                // Re-check: the toggle may have been switched off while we were waiting.
                guard isEnabled, !pending.contains(where: { $0.identifier == requestID }) else { return }
                let content = UNMutableNotificationContent()
                content.title = "Your weekly report is ready"
                content.body = "See how your recovery, sleep and strain changed this week. Trends › This week."
                content.sound = .default
                content.threadIdentifier = "weeklyReport"
                var when = DateComponents()
                when.weekday = 1        // Sunday
                when.hour = 18
                when.minute = 0
                let trigger = UNCalendarNotificationTrigger(dateMatching: when, repeats: true)
                center.add(UNNotificationRequest(identifier: requestID, content: content, trigger: trigger)) { _ in }
            }
        }
    }

    /// Whether the user turned notifications off for Band Lab in iOS Settings (so the toggles can say so).
    static func notificationsDenied(_ done: @escaping (Bool) -> Void) {
        UNUserNotificationCenter.current().getNotificationSettings { s in
            let denied = s.authorizationStatus == .denied
            DispatchQueue.main.async { done(denied) }
        }
    }
}
