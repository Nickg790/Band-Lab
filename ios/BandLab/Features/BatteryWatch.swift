import Combine
import Foundation

/// Learns how fast the band's battery drains, predicts when it runs out, and reminds you to charge at a good time:
/// during the day (9:00–20:00) when it won't last through the coming night and morning alarm — never at bedtime.
/// The WHOOP battery pack charges the band while you wear it.
final class BatteryWatch: ObservableObject {
    static let shared = BatteryWatch()

    struct Sample: Codable { var t: Double; var pct: Int }

    @Published private(set) var samples: [Sample] = []
    private var sub: AnyCancellable?
    private let key = "batterySamples"
    private let lastDayKey = "batteryReminderDay"
    private let lowKey = "batteryLowWarned"
    /// WHOOP 5.0 is rated for about two weeks; used until enough of your own data exists.
    static let defaultPerHour = 100.0 / (12 * 24)

    private init() {
        if let d = UserDefaults.standard.data(forKey: key),
           let s = try? JSONDecoder().decode([Sample].self, from: d) { samples = s }
    }

    func start() {
        sub = BandLink.shared.$battery.compactMap { $0 }.receive(on: DispatchQueue.main).sink { [weak self] in
            self?.record($0)
        }
    }

    private func record(_ pct: Int) {
        let now = Date().timeIntervalSince1970
        if let last = samples.last, last.pct == pct, now - last.t < 3600 { return }
        if let last = samples.last, now - last.t < 300, abs(last.pct - pct) < 2 { return }
        samples.append(Sample(t: now, pct: pct))
        samples.removeAll { now - $0.t > 10 * 86_400 }
        if let d = try? JSONEncoder().encode(samples) { UserDefaults.standard.set(d, forKey: key) }
        remind(pct)
    }

    /// % per hour, from stretches where the level fell or held (rises = charging, skipped). Nil until 6 h learned.
    var learnedPerHour: Double? {
        var drop = 0.0, hours = 0.0
        for (a, b) in zip(samples, samples.dropFirst()) {
            let dt = (b.t - a.t) / 3600
            guard dt > 0, dt < 12, b.pct <= a.pct else { continue }
            drop += Double(a.pct - b.pct); hours += dt
        }
        guard hours >= 6, drop >= 2 else { return nil }
        return drop / hours
    }

    var perHour: Double { learnedPerHour ?? Self.defaultPerHour }

    /// When the band is expected to run out (nil when the level is unknown).
    var emptyAt: Date? {
        guard let s = samples.last else { return nil }
        return Date(timeIntervalSince1970: s.t + Double(s.pct) / perHour * 3600)
    }

    var summary: String {
        guard let s = samples.last, let e = emptyAt else { return "Battery level not read yet" }
        let hours = e.timeIntervalSinceNow / 3600
        let left = hours >= 48 ? String(format: "about %.0f days", hours / 24) : String(format: "about %.0f h", max(0, hours))
        let f = DateFormatter(); f.dateFormat = "EEE h:mm a"
        return "\(s.pct)% · \(left) left (until \(f.string(from: e)))" + (learnedPerHour == nil ? " · still learning" : "")
    }

    /// Must last until the morning after the next night: the next alarm + 2 h, or 10:00 tomorrow without one.
    private func mustLastUntil(_ now: Date) -> Date {
        let cal = Calendar.current
        let tomorrow10 = cal.date(bySettingHour: 10, minute: 0, second: 0,
                                  of: cal.date(byAdding: .day, value: 1, to: now) ?? now) ?? now
        let cfg = AlarmConfig.current
        if cfg.enabled, let fire = cfg.nextFire(after: now) { return max(fire.addingTimeInterval(2 * 3600), tomorrow10) }
        return tomorrow10
    }

    private func remind(_ pct: Int) {
        let now = Date(), d = UserDefaults.standard
        if pct <= 10 {
            if !d.bool(forKey: lowKey) {
                d.set(true, forKey: lowKey)
                Notifier.post(id: "battery.low", title: "Band battery \(pct)%",
                              body: "Slide on the battery pack now — the band keeps recording while it charges.")
            }
            return
        }
        if pct >= 30 { d.set(false, forKey: lowKey) }
        let hour = Calendar.current.component(.hour, from: now)
        guard (9..<20).contains(hour), let empty = emptyAt, empty < mustLastUntil(now) else { return }
        let day = DateFormatter.localizedString(from: now, dateStyle: .short, timeStyle: .none)
        guard d.string(forKey: lastDayKey) != day else { return }
        d.set(day, forKey: lastDayKey)
        let f = DateFormatter(); f.dateFormat = "EEE h:mm a"
        Notifier.post(id: "battery.charge", title: "Charge your band today",
                      body: "\(pct)% left — it would run out around \(f.string(from: empty)), before your morning. "
                          + "Slide on the battery pack now while you're up so it's full for tonight.")
    }
}
