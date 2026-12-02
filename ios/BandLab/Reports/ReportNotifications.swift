import Foundation
import UserNotifications

/// Glue for the reports: the morning summary after a new night is scored, the Sunday-evening weekly report
/// notification, and the body-clock refresh. Engine calls `afterRecompute` on the main thread.
enum Reports {
    static let morningKey = "morningSummaryOn"          // toggles (on by default), shown in the weekly report screen
    static let weeklyKey = "weeklyReportNotifyOn"
    private static var started = false

    static func isOn(_ key: String) -> Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    /// Main thread. `previousNewest` = the newest main night's onset before this recompute.
    static func afterRecompute(previousNewest: Int?, nights: [Night]) {
        start()
        MorningSummary.check(previousNewest: previousNewest, nights: nights)
        BodyClock.shared.refresh(nights: nights)
    }

    /// Watches the ~10 s band heartbeat (it also runs in the background while the band is connected) so the weekly
    /// report can be announced on Sunday from 18:00 when the app is running. Safe to call repeatedly.
    static func start() {
        guard !started else { return }
        started = true
        NotificationCenter.default.addObserver(forName: .bandTick, object: nil, queue: .main) { _ in
            WeeklyReminder.check()
        }
    }

    static func post(id: String, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil)) { _ in }
    }
}

/// "Recovery 62% 🟡 · Slept 7h 12m · HRV 78 ms — strain target 10–14", once per night.
enum MorningSummary {
    private static let lastKey = "morningSummaryLastOnset"

    static func check(previousNewest: Int?, nights: [Night]) {
        guard Reports.isOn(Reports.morningKey), let n = nights.last(where: { $0.isNap != true }),
              n.onset != previousNewest else { return }
        let now = Int(Date().timeIntervalSince1970)
        // only a fresh, real night: woke within the last 3 h and slept at least 3 h
        guard n.wake <= now, now - n.wake <= 3 * 3600, n.asleepMin >= 180,
              UserDefaults.standard.integer(forKey: lastKey) != n.onset else { return }
        UserDefaults.standard.set(n.onset, forKey: lastKey)
        Reports.post(id: "morningSummary", title: "Good morning", body: text(n))
    }

    static func text(_ n: Night) -> String {
        var parts: [String] = []
        if let r = n.recovery {
            parts.append("Recovery \(Int(r.rounded()))% " + (r >= 67 ? "🟢" : r >= 34 ? "🟡" : "🔴"))
        }
        parts.append("Slept " + ClockMath.hm(n.asleepMin))
        if let h = n.hrv { parts.append("HRV \(Int(h.rounded())) ms") }
        var s = parts.joined(separator: " · ")
        if let t = StrainScale.target(recovery: n.recovery) {
            s += " — strain target \(Int(t.lowerBound))–\(Int(t.upperBound))"
        }
        return s
    }
}

/// Sunday 18:00+ (if the app runs then): a one-line summary of the week, once per Sunday.
enum WeeklyReminder {
    private static let lastKey = "weeklyReportNotifiedDay"

    static func check(now: Date = Date()) {
        let cal = Calendar.current
        guard Reports.isOn(Reports.weeklyKey), cal.component(.weekday, from: now) == 1,
              cal.component(.hour, from: now) >= 18 else { return }
        let day = WeeklyReport.dayKey.string(from: now)
        guard UserDefaults.standard.string(forKey: lastKey) != day else { return }
        let report = WeeklyReport.make(nights: Engine.shared.nights, checkIns: [], now: now)
        guard !report.thisWeek.isEmpty else { return }
        UserDefaults.standard.set(day, forKey: lastKey)
        Reports.post(id: "weeklyReport", title: "Your week", body: text(report))
    }

    static func text(_ r: WeeklyReport) -> String {
        var parts: [String] = []
        if let m = r.recovery, let v = m.now {
            var s = "Recovery \(Int(v.rounded()))% avg"
            if let b = m.before { s += String(format: " (%+.0f vs last week)", v - b) }
            parts.append(s)
        }
        if let v = r.sleepHours?.now { parts.append("sleep " + ClockMath.hm(v * 60)) }
        if let v = r.strain?.now { parts.append(String(format: "strain %.1f", v)) }
        return parts.joined(separator: " · ") + ". Open Trends › This week for the full report."
    }
}
