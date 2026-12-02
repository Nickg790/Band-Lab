import Combine
import Foundation
import UserNotifications

/// Band buzz alerts: high stress, workout zone guard, bedtime reminder and a countdown timer.
///
/// Settings live in UserDefaults (the settings screen binds to the same keys with @AppStorage), all off by default.
/// Everything is driven from `.bandTick` (~every 10 s while the band is connected, also in the background) and, for
/// the zone guard, from each live heart-rate reading. All state is handled on the main thread; only the stress
/// calculation (reading band history from the database) runs on a background queue.
final class BandAlerts: ObservableObject {
    static let shared = BandAlerts()

    /// UserDefaults keys (shared with BandFeaturesView's @AppStorage).
    enum Key {
        static let stressOn = "alerts.stress.on"
        static let stressMinutes = "alerts.stress.minutes"         // default 10
        static let zoneOn = "alerts.zone.on"
        static let zoneTarget = "alerts.zone.target"               // 1–5, default 2
        static let bedtimeOn = "alerts.bedtime.on"
        static let bedtimeEarly = "alerts.bedtime.early"           // minutes before bedtime, default 0
        static let timerEnd = "alerts.timer.end"                   // unix seconds, 0 = no timer
        static let timerLength = "alerts.timer.length"             // seconds
        static let lastStress = "alerts.stress.last"               // unix seconds of the last stress alert
        static let bedtimeFired = "alerts.bedtime.fired"           // unix seconds of the last bedtime buzz
        static let bedtimeScheduled = "alerts.bedtime.scheduled"   // unix seconds the notification is set for
    }

    /// Notification identifiers (one pending request each; a new one replaces the old).
    private enum NoteID {
        static let stress = "bandlab.alerts.stress"
        static let bedtime = "bandlab.alerts.bedtime"
        static let timer = "bandlab.alerts.timer"
    }

    static let stressThreshold = 67.0
    static let stressCooldown: TimeInterval = 60 * 60
    static let zoneOutside: TimeInterval = 20          // seconds out of the zone before buzzing
    static let zoneCooldown: TimeInterval = 60

    // Vibration patterns (only effects that actually vibrate on this band: 47–50 buzz, 16 = 1 s alert).
    static func pause(_ ms: Int) -> UInt8 { UInt8(0x80 | min(127, ms / 10)) }
    static let gentle: [UInt8] = [50, BandAlerts.pause(400), 50, BandAlerts.pause(400), 50]   // stress: three soft taps
    static let bedtimePattern: [UInt8] = [49, BandAlerts.pause(500), 49]
    static let zoneLow: [UInt8] = [47]   // below the zone: one buzz
    static let zoneHigh: [UInt8] = [47, BandAlerts.pause(250), 47]   // above the zone: two buzzes
    static let timerPattern: [UInt8] = [16, BandAlerts.pause(500), 16, BandAlerts.pause(500), 16]   // 1 s alert × 3

    // Shown on the settings screen.
    @Published private(set) var stressNote = ""
    @Published private(set) var nextBedtime: Date?
    @Published private(set) var timerEnd: Date?
    @Published private(set) var timerFinished: Date?

    private let defaults = UserDefaults.standard
    private let work = DispatchQueue(label: "bandlab.alerts", qos: .utility)
    private var started = false
    private var lastMinuteCheck = Date.distantPast
    private var lastSyncAsk = Date.distantPast
    private var stressChecking = false
    private var hrSub: AnyCancellable?
    // zone guard
    private var outSide = 0                 // -1 below, +1 above, 0 in the zone
    private var outSince: Date?
    private var lastZoneBuzz = Date.distantPast

    private init() {
        let end = defaults.double(forKey: Key.timerEnd)
        timerEnd = end > 0 ? Date(timeIntervalSince1970: end) : nil
    }

    // MARK: settings

    var stressMinutes: Int { max(3, defaults.object(forKey: Key.stressMinutes) as? Int ?? 10) }
    var zoneTarget: Int { max(1, min(5, defaults.object(forKey: Key.zoneTarget) as? Int ?? 2)) }
    var bedtimeEarly: Int { max(0, defaults.object(forKey: Key.bedtimeEarly) as? Int ?? 0) }

    /// Called at launch: hook into the band heartbeat and the live heart rate.
    func start() {
        guard !started else { return }
        started = true
        // .bandTick is posted on the Bluetooth queue; hop to main without blocking the poster.
        NotificationCenter.default.addObserver(forName: .bandTick, object: nil, queue: nil) { [weak self] _ in
            DispatchQueue.main.async { self?.tick() }
        }
        hrSub = BandLink.shared.$liveHR
            .receive(on: DispatchQueue.main)
            .sink { [weak self] hr in self?.zoneGuard(hr) }
        DispatchQueue.main.async { self.refreshBedtime(); self.checkTimer() }
    }

    /// The settings screen calls this after any change (re-plans the bedtime reminder, asks for notifications).
    func settingsChanged() {
        if defaults.bool(forKey: Key.stressOn) || defaults.bool(forKey: Key.bedtimeOn) {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
        if !defaults.bool(forKey: Key.stressOn) { stressNote = "" }
        if !defaults.bool(forKey: Key.zoneOn) { outSide = 0; outSince = nil }
        lastMinuteCheck = .distantPast
        refreshBedtime()
    }

    // MARK: heartbeat

    private func tick() {
        checkTimer()
        // The heavier checks run at most once a minute.
        guard Date().timeIntervalSince(lastMinuteCheck) >= 55 else { return }
        lastMinuteCheck = Date()
        refreshBedtime()
        if defaults.bool(forKey: Key.stressOn) { checkStress() }
    }

    // MARK: high stress

    /// Stress minute by minute (Stress.minutes, the same score as the Stress screen) over the most recent band data.
    /// Alerts when every scored still minute of the last N minutes is ≥ 67, at least 70 % of them are scored, and
    /// none was exercise. Band history reaches the phone in syncs, so the newest data can be a few minutes old.
    private func checkStress() {
        guard !stressChecking else { return }
        stressChecking = true
        let n = stressMinutes
        let nights = Engine.shared.nights
        work.async {
            let now = Int(Date().timeIntervalSince1970)
            // N minutes + 5 minutes of beat-to-beat warm-up (5-min HRV window) + up to 20 min of sync lag.
            let rows = Engine.load(from: now - (n + 25) * 60, to: now)
            let minutes = Stress.minutes(rows[...], nights: nights)
            DispatchQueue.main.async {
                self.stressChecking = false
                self.evaluateStress(minutes, n: n)
            }
        }
    }

    private func evaluateStress(_ minutes: [Stress.Minute], n: Int) {
        guard let end = minutes.last?.date else {
            stressNote = "No recent band data yet"
            askForSync()
            return
        }
        let age = Date().timeIntervalSince(end)
        // Ask the band for fresher history (it otherwise syncs about every 15 min in the background).
        if age > 5 * 60 { askForSync() }
        guard age < 20 * 60 else { stressNote = "Waiting for fresh band data"; return }

        let window = minutes.filter { $0.date > end.addingTimeInterval(-Double(n) * 60) }
        let scored = window.compactMap(\.value)
        if let last = scored.last {
            stressNote = String(format: "Latest stress %.0f (%@) at %@", last, Stress.label(last),
                                end.formatted(date: .omitted, time: .shortened))
        } else {
            stressNote = window.contains(where: \.active) ? "Active recently (exercise isn't counted as stress)"
                                                          : "Needs a few still minutes of beat-to-beat data"
        }
        let needed = Int((0.7 * Double(n)).rounded(.up))
        let high = !window.contains(where: \.active) && scored.count >= needed
            && scored.allSatisfy { $0 >= Self.stressThreshold }
        guard high else { return }

        let last = Date(timeIntervalSince1970: defaults.double(forKey: Key.lastStress))
        // Cooldown, and never alert twice for the same stretch of data.
        guard Date().timeIntervalSince(last) >= Self.stressCooldown, end > last else { return }
        defaults.set(Date().timeIntervalSince1970, forKey: Key.lastStress)
        BandLink.shared.buzz(effects: Self.gentle)
        notify(id: NoteID.stress, title: "Stress high",
               body: "Stress high for \(n) min — try 2 minutes of breathing.")
    }

    private func askForSync() {
        guard Date().timeIntervalSince(lastSyncAsk) >= 5 * 60 else { return }
        lastSyncAsk = Date()
        BandLink.shared.requestSync()
    }

    // MARK: workout zone guard

    private func zoneGuard(_ hr: Int?) {
        guard defaults.bool(forKey: Key.zoneOn), let hr else { outSide = 0; outSince = nil; return }
        let target = zoneTarget
        let z = HeartZones.zone(Double(hr))
        let side = z < target ? -1 : z > target ? 1 : 0
        guard side != 0 else { outSide = 0; outSince = nil; return }
        if side != outSide { outSide = side; outSince = Date(); return }
        guard let since = outSince, Date().timeIntervalSince(since) >= Self.zoneOutside,
              Date().timeIntervalSince(lastZoneBuzz) >= Self.zoneCooldown else { return }
        lastZoneBuzz = Date()
        BandLink.shared.buzz(effects: side < 0 ? Self.zoneLow : Self.zoneHigh)
    }

    // MARK: bedtime reminder

    /// Recommended bedtime, the same rule as the Today coaching card: the latest night's sleep need ÷ 0.93 (you're
    /// asleep about 93 % of the time in bed) before the next band alarm, or else before your usual wake time
    /// (the median wake time of the last 7 nights).
    static func recommendedBedtime(nights: [Night], now: Date = Date()) -> (bed: Date, wake: Date, needMin: Double)? {
        guard let night = nights.last else { return nil }
        let cal = Calendar.current
        let wake: Date
        if let next = AlarmConfig.current.nextFire(after: now) {
            wake = next
        } else {
            let wakes = nights.suffix(7).map { n -> Int in
                let c = cal.dateComponents([.hour, .minute], from: n.date)
                return (c.hour ?? 7) * 60 + (c.minute ?? 0)
            }.sorted()
            let m = wakes[wakes.count / 2]
            guard let t = cal.nextDate(after: now, matching: DateComponents(hour: m / 60, minute: m % 60),
                                       matchingPolicy: .nextTime) else { return nil }
            wake = t
        }
        let need = night.sleepNeedMin > 0 ? night.sleepNeedMin : 480
        return (wake.addingTimeInterval(-(need / 0.93) * 60), wake, need)
    }

    /// Plans the bedtime notification and buzzes the band when the reminder time has come.
    private func refreshBedtime() {
        let center = UNUserNotificationCenter.current()
        guard defaults.bool(forKey: Key.bedtimeOn),
              let r = Self.recommendedBedtime(nights: Engine.shared.nights) else {
            nextBedtime = nil
            center.removePendingNotificationRequests(withIdentifiers: [NoteID.bedtime])
            defaults.removeObject(forKey: Key.bedtimeScheduled)
            return
        }
        let early = bedtimeEarly
        let remind = r.bed.addingTimeInterval(-Double(early) * 60)
        nextBedtime = remind
        let body = (early > 0 ? "In \(early) min: " : "") + "be in bed by "
            + r.bed.formatted(date: .omitted, time: .shortened)
            + String(format: " for the %.1f h of sleep you need (wake ", r.needMin / 60)
            + r.wake.formatted(date: .omitted, time: .shortened) + ")."
        let now = Date()

        // Notification at the reminder time (re-planned only when the time moves by more than a minute).
        let scheduled = defaults.double(forKey: Key.bedtimeScheduled)
        if remind > now.addingTimeInterval(30), abs(scheduled - remind.timeIntervalSince1970) > 60 {
            notify(id: NoteID.bedtime, title: "Bedtime", body: body, at: remind)
            defaults.set(remind.timeIntervalSince1970, forKey: Key.bedtimeScheduled)
        }

        // Band buzz once the time has come (within 30 min; once per evening).
        let lastFired = defaults.double(forKey: Key.bedtimeFired)
        if now >= remind, now < remind.addingTimeInterval(30 * 60), now.timeIntervalSince1970 - lastFired > 6 * 3600 {
            defaults.set(now.timeIntervalSince1970, forKey: Key.bedtimeFired)
            BandLink.shared.buzz(effects: Self.bedtimePattern)
            // The planned notification has already been delivered by iOS; post one only if none was planned.
            if abs(scheduled - remind.timeIntervalSince1970) > 60 {
                notify(id: NoteID.bedtime, title: "Bedtime", body: body)
            }
        }
    }

    // MARK: timer

    func startTimer(seconds: Int) {
        let s = max(1, seconds)
        let end = Date().addingTimeInterval(TimeInterval(s))
        defaults.set(end.timeIntervalSince1970, forKey: Key.timerEnd)
        defaults.set(s, forKey: Key.timerLength)
        timerEnd = end
        timerFinished = nil
        // Fallback: iOS shows this even if the band is out of range or the app is suspended.
        notify(id: NoteID.timer, title: "Timer done", body: "Your \(Self.durationText(s)) timer has finished.", at: end)
    }

    func cancelTimer() {
        clearTimer()
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [NoteID.timer])
    }

    var timerLength: Int { defaults.integer(forKey: Key.timerLength) }

    /// Called from the heartbeat and every second by the timer screen: buzzes the band when the time is up.
    func checkTimer() {
        guard let end = timerEnd, Date() >= end else { return }
        clearTimer()
        timerFinished = end
        // A very late check (band was out of range) only leaves the notification; don't buzz minutes later.
        if Date().timeIntervalSince(end) < 10 * 60 { BandLink.shared.buzz(effects: Self.timerPattern) }
    }

    private func clearTimer() {
        defaults.set(0.0, forKey: Key.timerEnd)
        timerEnd = nil
    }

    static func durationText(_ seconds: Int) -> String {
        let m = seconds / 60, s = seconds % 60
        if s == 0 { return m >= 60 && m % 60 == 0 ? "\(m / 60) h" : "\(m) min" }
        return m > 0 ? "\(m) min \(s) s" : "\(s) s"
    }

    // MARK: notifications

    /// A local notification now (`at` nil) or at a time; a request with the same id replaces the previous one.
    private func notify(id: String, title: String, body: String, at date: Date? = nil) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let trigger = date.map { UNTimeIntervalNotificationTrigger(timeInterval: max(1, $0.timeIntervalSinceNow), repeats: false) }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }
}
