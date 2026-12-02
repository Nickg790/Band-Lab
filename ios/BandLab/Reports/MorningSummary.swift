import Foundation
import UserNotifications

/// Morning summary: one local notification as soon as this morning's main sleep has been scored, e.g.
///   "Recovery 62% 🟡"
///   "Slept 7h 12m (sleep 84%, restorative 41% est.) · HRV 78 ms · RHR 49 · Today's strain target 10–14"
///
/// `Engine.recompute` calls `check(nights:dataUntil:)` on its work queue after every rescore. That also happens while
/// the app was woken in the background by the band (Bluetooth), so nothing here touches UIKit or the main thread.
/// Tapping the notification simply opens the app (no custom action).
enum MorningSummary {

    // MARK: settings

    /// UserDefaults key of the on/off switch (for a settings row: `@AppStorage(MorningSummary.enabledKey)` with a
    /// default of `true`, or bind to `MorningSummary.enabled`).
    static let enabledKey = "morningSummaryEnabled"

    /// Whether the morning summary is posted. Default on.
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    // MARK: rules

    /// Notification identifier: a newer summary replaces an older one still sitting in Notification Center.
    static let notificationID = "morningSummary"

    /// The night must have ended (wake) within this long before now…
    private static let recentWakeS = 4 * 3600
    /// …and never be older than this (e.g. first launch after a long gap). Implied by `recentWakeS` today; kept as
    /// a separate hard limit so loosening the first rule can't produce stale summaries.
    private static let maxAgeS = 12 * 3600
    /// The band must have recorded at least this much data after the wake time. A sync while you are still asleep
    /// ends the night at the last record (it looks like a wake-up); requiring some awake time after it avoids a
    /// summary in the middle of the night.
    private static let awakeConfirmS = 15 * 60

    private static let lastOnsetKey = "morningSummaryLastOnset"
    private static let lastWakeKey = "morningSummaryLastWake"
    private static let lock = NSLock()

    // MARK: check

    /// Posts the summary if the newest main night is new, recent and has a recovery score. Safe from any thread.
    /// - Parameters:
    ///   - nights: the stored nights after the rescore (naps are ignored).
    ///   - dataUntil: unix time of the newest raw band record used by the rescore.
    static func check(nights: [Night], dataUntil: Int?, now: Date = Date()) {
        guard enabled,
              let night = nights.filter({ $0.isNap != true }).max(by: { $0.onset < $1.onset }),
              night.recovery != nil else { return }
        let t = Int(now.timeIntervalSince1970)
        let sinceWake = t - night.wake
        guard sinceWake >= 0, sinceWake <= recentWakeS, sinceWake <= maxAgeS,
              let until = dataUntil, until - night.wake >= awakeConfirmS,
              let text = summary(for: night) else { return }

        // Once per night. A rescore can shift the same night's onset a little, so a night that started before the
        // last notified one ended counts as the same night too.
        lock.lock()
        let defaults = UserDefaults.standard
        let lastOnset = defaults.integer(forKey: lastOnsetKey)
        let lastWake = defaults.integer(forKey: lastWakeKey)
        guard night.onset != lastOnset, night.onset > lastWake else { lock.unlock(); return }
        defaults.set(night.onset, forKey: lastOnsetKey)
        defaults.set(night.wake, forKey: lastWakeKey)
        lock.unlock()

        post(title: text.title, body: text.body)
    }

    // MARK: text

    /// Title and body for a scored night (nil without a recovery score).
    static func summary(for night: Night) -> (title: String, body: String)? {
        guard let recovery = night.recovery else { return nil }
        let r = Int(recovery.rounded())
        // Colour from the rounded value so the emoji always agrees with the number shown.
        let title = "Recovery \(r)% \(emoji(recovery: Double(r)))"

        let asleep = Int(night.asleepMin.rounded())
        var sleep = "Slept \(asleep / 60)h \(asleep % 60)m (sleep \(Int(night.sleepPerformance.rounded()))%"
        if let restorative = night.restorativePct {
            sleep += ", restorative \(Int(restorative.rounded()))% est."     // stages are an estimate
        }
        sleep += ")"
        var parts = [sleep]
        if let hrv = night.hrv { parts.append("HRV \(Int(hrv.rounded())) ms") }
        if let rhr = night.rhr { parts.append("RHR \(Int(rhr.rounded()))") }
        if let target = StrainScale.target(recovery: recovery) {
            parts.append("Today's strain target \(targetText(target))")
        }
        var body = parts.joined(separator: " · ")
        if (night.illnessSigns ?? 0) >= 2 {
            body += "\nYour body may be fighting something — take it easy."
        }
        return (title, body)
    }

    /// Same bands as `Theme.recovery`: red < 34, yellow 34–66, green ≥ 67.
    static func emoji(recovery: Double) -> String {
        recovery >= 67 ? "🟢" : recovery >= 34 ? "🟡" : "🔴"
    }

    /// "10–14", or "up to 10" for a range starting at 0.
    private static func targetText(_ range: ClosedRange<Double>) -> String {
        let lo = Int(range.lowerBound), hi = Int(range.upperBound)
        return lo == 0 ? "up to \(hi)" : "\(lo)–\(hi)"
    }

    // MARK: posting

    /// Hands the notification to iOS right away. In the background the app may be suspended moments after the
    /// rescore, so an expiring-activity assertion keeps it alive until iOS has accepted the request (thread-safe,
    /// unlike UIApplication's background tasks which belong to the main actor).
    private static func post(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.threadIdentifier = notificationID
        let request = UNNotificationRequest(identifier: notificationID, content: content, trigger: nil)

        let accepted = DispatchSemaphore(value: 0)
        UNUserNotificationCenter.current().add(request) { error in
            if let error { print("MorningSummary: notification not added: \(error)") }
            accepted.signal()
        }
        ProcessInfo.processInfo.performExpiringActivity(withReason: "Band Lab morning summary") { expired in
            // `expired` is true when iOS is about to suspend us: return at once (the request is already handed over).
            if !expired { _ = accepted.wait(timeout: .now() + 10) }
        }
    }
}
