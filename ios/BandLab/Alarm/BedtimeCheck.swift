import Foundation

/// Nightly readiness check: find problems at bedtime, not at 7 AM.
///
/// It works as a dead-man's switch. A local notification ("Band Lab can't reach your band…") is always scheduled for
/// the next check time (default 22:00, only on evenings before an alarm morning). While the band is connected, every
/// `.bandTick` that finds everything healthy (data channel open, alarm confirmed by the band, battery ≥ 25 %) pushes
/// that fallback on to the next day's check. So if the app is closed, the band is out of range or Bluetooth is off,
/// nothing pushes it and the warning fires. If a tick lands within ±5 min of the check time and something specific
/// is wrong, a notification naming the problem goes out right away instead.
final class BedtimeCheck {
    static let shared = BedtimeCheck()

    static let enabledKey = "bedtimeCheckOn"
    static let minuteKey = "bedtimeCheckMinute"           // minutes after midnight
    static let defaultMinute = 22 * 60

    private static let deadmanID = "bedtime.deadman"
    private static let problemID = "bedtime.problem"
    private static let window: TimeInterval = 5 * 60

    private var observer: NSObjectProtocol?
    private var scheduled: (at: Date, added: Date)?       // what the fallback is currently set for

    /// The check time already reported with a specific notification (once per evening).
    private var reportedCheck: Date? {
        get { UserDefaults.standard.object(forKey: "bedtimeReported") as? Date }
        set { UserDefaults.standard.set(newValue, forKey: "bedtimeReported") }
    }

    var enabled: Bool { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }
    var minuteOfDay: Int { UserDefaults.standard.object(forKey: Self.minuteKey) as? Int ?? Self.defaultMinute }

    struct Problem: Identifiable {
        let id: String
        let title: String
        let fix: String
        let severe: Bool
    }

    func start() {
        AppExpiry.scheduleReminders()
        guard observer == nil else { return }
        // .bandTick is posted on the Bluetooth queue; BandLink's published values belong to the main thread.
        observer = NotificationCenter.default.addObserver(forName: .bandTick, object: nil, queue: .main) { [weak self] _ in
            self?.evaluate()
        }
        refresh()
    }

    /// Settings changed (alarm or check time): put the fallback on the next check time, or remove it.
    func refresh() {
        guard enabled, let next = nextCheck(after: Date()) else { cancelFallback(); return }
        scheduleFallback(at: next, force: true)
    }

    /// Everything that would stop tomorrow's alarm from working, as of right now. Empty = healthy.
    static func problems(link: BandLink) -> [Problem] {
        var out: [Problem] = []
        if !link.dataChannel {
            out.append(Problem(id: "link", title: "Band not connected",
                               fix: "Your band alarm and anti-snooze may not work. Open Band Lab near the band.", severe: true))
        } else if !link.alarmNote.contains("✓") {
            out.append(Problem(id: "alarm", title: "Tomorrow's alarm isn't confirmed by the band",
                               fix: "Open the Alarm screen with the band nearby so it can be set again.", severe: true))
        }
        if let b = link.battery {
            if b < 25 {
                out.append(Problem(id: "battery", title: "Band battery \(b) %",
                                   fix: "Charge it before you sleep (slide on the battery pack) so it lasts through the alarm.",
                                   severe: b < 10))
            }
        } else if link.dataChannel {
            out.append(Problem(id: "battery", title: "Band battery level unknown",
                               fix: "Make sure the band is charged before you sleep.", severe: false))
        }
        return out
    }

    /// True from 2 h before tonight's check until the alarm it guards (when the warnings are worth showing on Today).
    func inBedtimeWindow(_ now: Date = Date()) -> Bool {
        guard enabled else { return false }
        for offset in -1...1 {
            guard let check = checkTime(dayOffset: offset, from: now), let fire = alarmMorning(after: check) else { continue }
            if now >= check.addingTimeInterval(-2 * 3600) && now < fire { return true }
        }
        return false
    }

    // MARK: running

    private func evaluate() {
        guard enabled, AlarmConfig.current.enabled else { cancelFallback(); return }
        let now = Date()
        let problems = Self.problems(link: BandLink.shared)
        if let check = checkTime(near: now), !problems.isEmpty {
            guard reportedCheck != check else { return }
            reportedCheck = check
            let body = problems.map { "\($0.title) — \($0.fix)" }.joined(separator: "\n")
            Notifier.post(id: Self.problemID, title: "Bedtime check: fix this before you sleep", body: body)
            // They've been told exactly what's wrong; tonight's generic fallback isn't needed any more.
            scheduleFallback(at: nextCheck(after: check.addingTimeInterval(Self.window)))
        } else if problems.isEmpty {
            // Healthy: the fallback only needs to fire at a check we can't vouch for.
            scheduleFallback(at: nextCheck(after: now.addingTimeInterval(Self.window)))
        }
    }

    private func scheduleFallback(at date: Date?, force: Bool = false) {
        guard let date else { cancelFallback(); return }
        // Re-adding every 10 s is pointless; re-add when the time changes, or every 15 min in case an add failed.
        if !force, let s = scheduled, s.at == date, Date().timeIntervalSince(s.added) < 15 * 60 { return }
        scheduled = (date, Date())
        Notifier.schedule(id: Self.deadmanID, title: "Bedtime check",
                          body: "Band Lab can't reach your band — your band alarm and anti-snooze may not work. Open the app near the band.",
                          at: date)
    }

    private func cancelFallback() {
        scheduled = nil
        Notifier.cancel([Self.deadmanID])
    }

    // MARK: times

    private func checkTime(dayOffset: Int, from now: Date) -> Date? {
        let cal = Calendar.current
        guard let day = cal.date(byAdding: .day, value: dayOffset, to: now) else { return nil }
        return cal.date(bySettingHour: minuteOfDay / 60, minute: minuteOfDay % 60, second: 0, of: day)
    }

    /// The alarm the check at `check` guards: the next ring within 16 h (i.e. the following morning), if any.
    private func alarmMorning(after check: Date) -> Date? {
        guard let fire = AlarmConfig.current.nextFire(after: check), fire.timeIntervalSince(check) < 16 * 3600 else { return nil }
        return fire
    }

    /// The next check time after `date` that is followed by an alarm morning.
    func nextCheck(after date: Date) -> Date? {
        for offset in 0..<9 {
            if let c = checkTime(dayOffset: offset, from: date), c > date, alarmMorning(after: c) != nil { return c }
        }
        return nil
    }

    /// The check time within ±5 min of `now`, if any.
    private func checkTime(near now: Date) -> Date? {
        for offset in -1...1 {
            if let c = checkTime(dayOffset: offset, from: now), abs(now.timeIntervalSince(c)) <= Self.window,
               alarmMorning(after: c) != nil { return c }
        }
        return nil
    }
}
