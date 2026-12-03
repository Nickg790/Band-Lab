import Foundation

/// The band's own vibration alarm. The band rings by itself at the set time (even with the phone off);
/// the app re-arms the next occurrence after every ring and every sync.
///
/// Pattern bytes follow the official app's alarm format (OpenHoop provenance): eight waveform effects,
/// effect loops, pattern loops, duration. A byte with the top bit set is a pause of (value & 0x7F) × 10 ms.
/// Only the buzz effects (47–50) and the long alerts (15, 16) vibrate on the band, so every pattern is built
/// from those.
struct AlarmConfig: Codable, Equatable {
    enum Style: String, Codable, CaseIterable, Identifiable {
        case alert, buzz, pulse, rise, knock
        var id: String { rawValue }
        var name: String {
            switch self {
            case .alert: return "Alert"
            case .buzz: return "Buzz"
            case .pulse: return "Pulse"
            case .rise: return "Gentle rise"
            case .knock: return "Double knock"
            }
        }
    }

    enum Strength: Int, Codable, CaseIterable, Identifiable {
        case gentle = 0, medium = 1, strong = 2, max = 3
        var id: Int { rawValue }
        var name: String { ["Gentle", "Medium", "Strong", "Max"][rawValue] }
    }

    var enabled = false
    var hour = 7
    var minute = 0
    var weekdays: Set<Int> = Set(1...7)          // Calendar weekday numbers, 1 = Sunday
    var style: Style = .alert
    var strength: Strength = .strong
    var durationSeconds = 60

    // Wake guard ("anti-snooze")
    var antiSnooze = true                         // keep ringing until you're provably up
    var stepsToDismiss = 40                       // walking this many steps counts as up
    var phoneBackup = true                        // iPhone system alarms as backup (ring even on silent)
    var autoRearm = true                          // check the band keeps holding the alarm; put it back if it lost it
    var relapseWatch = true                       // ring again if you fall back asleep after getting up
    var watchMinutes = 20

    // Smart wake: ring up to `smartWindowMin` minutes BEFORE the set time if you're in a lighter phase of sleep.
    var smartWake = false
    var smartWindowMin = 20

    // Allowed ranges (the Alarm screen's steppers use the same ones). Anything outside is clamped on load and save,
    // so no saved combination can produce an alarm that doesn't work.
    static let durationRange = 10...240
    static let stepsRange = 20...300
    static let watchRange = 5...60
    static let smartWindowRange = 10...30

    static var current: AlarmConfig {
        get {
            guard let d = UserDefaults.standard.data(forKey: "alarm"),
                  let a = try? JSONDecoder().decode(AlarmConfig.self, from: d) else { return AlarmConfig() }
            return a.validated
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue.validated), forKey: "alarm") }
    }

    /// The same settings with every number inside its allowed range and at least one weekday.
    var validated: AlarmConfig {
        var a = self
        func clamp(_ v: Int, _ r: ClosedRange<Int>) -> Int { min(r.upperBound, max(r.lowerBound, v)) }
        a.hour = clamp(hour, 0...23)
        a.minute = clamp(minute, 0...59)
        a.weekdays = weekdays.filter { (1...7).contains($0) }
        if a.weekdays.isEmpty { a.weekdays = Set(1...7) }
        a.durationSeconds = clamp(durationSeconds, Self.durationRange)
        a.stepsToDismiss = clamp(stepsToDismiss, Self.stepsRange)
        a.watchMinutes = clamp(watchMinutes, Self.watchRange)
        a.smartWindowMin = clamp(smartWindowMin, Self.smartWindowRange)
        return a
    }

    init() {}

    // Tolerate settings saved by older versions (missing keys fall back to defaults).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AlarmConfig()
        enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? d.enabled
        hour = (try? c.decode(Int.self, forKey: .hour)) ?? d.hour
        minute = (try? c.decode(Int.self, forKey: .minute)) ?? d.minute
        weekdays = (try? c.decode(Set<Int>.self, forKey: .weekdays)) ?? d.weekdays
        style = (try? c.decode(Style.self, forKey: .style)) ?? d.style
        strength = (try? c.decode(Strength.self, forKey: .strength)) ?? d.strength
        durationSeconds = (try? c.decode(Int.self, forKey: .durationSeconds)) ?? d.durationSeconds
        antiSnooze = (try? c.decode(Bool.self, forKey: .antiSnooze)) ?? d.antiSnooze
        stepsToDismiss = (try? c.decode(Int.self, forKey: .stepsToDismiss)) ?? d.stepsToDismiss
        phoneBackup = (try? c.decode(Bool.self, forKey: .phoneBackup)) ?? d.phoneBackup
        autoRearm = (try? c.decode(Bool.self, forKey: .autoRearm)) ?? d.autoRearm
        relapseWatch = (try? c.decode(Bool.self, forKey: .relapseWatch)) ?? d.relapseWatch
        watchMinutes = (try? c.decode(Int.self, forKey: .watchMinutes)) ?? d.watchMinutes
        smartWake = (try? c.decode(Bool.self, forKey: .smartWake)) ?? d.smartWake
        smartWindowMin = (try? c.decode(Int.self, forKey: .smartWindowMin)) ?? d.smartWindowMin
    }

    /// The next time this alarm should ring, after `now`.
    func nextFire(after now: Date = Date()) -> Date? {
        guard enabled, !weekdays.isEmpty else { return nil }
        let cal = Calendar.current
        for dayOffset in 0..<8 {
            guard let day = cal.date(byAdding: .day, value: dayOffset, to: now),
                  let t = cal.date(bySettingHour: hour, minute: minute, second: 0, of: day) else { continue }
            if t > now.addingTimeInterval(30), weekdays.contains(cal.component(.weekday, from: t)) { return t }
        }
        return nil
    }

    private static func pause(_ ms: Int) -> UInt8 { UInt8(0x80 | min(127, ms / 10)) }

    /// Eight waveform-effect bytes for the chosen style and strength (only effects the band plays).
    var effects: [UInt8] {
        let s = min(strength.rawValue, 2)
        let buzz: UInt8 = [50, 48, 47][s]                 // buzz 40 % / 80 % / 100 %
        let p = Self.pause
        // Max: the strongest effects back to back with almost no gaps — one pass lasts ~6–8 s, so the band's 7
        // repeats give close to a minute of near-continuous strong vibration (feels much stronger than 100 % with
        // pauses).
        if strength == .max {
            switch style {
            case .alert: return [16, 16, 16, p(150), 16, 16, 16, p(150)]
            case .buzz:  return [47, 47, 47, 47, 47, 47, 47, 47]
            case .pulse: return [16, p(200), 16, p(200), 16, p(200), 16, p(200)]
            case .rise:  return [49, 48, 47, 47, 16, 16, 16, 16]
            case .knock: return [47, p(100), 47, p(300), 16, p(100), 16, p(300)]
            }
        }
        switch style {
        case .alert:
            let e: UInt8 = [49, 15, 16][s]                // buzz 60 % / 750 ms alert / 1000 ms alert
            return [e, p(300), e, p(300), e, p(300), e, p(600)]
        case .buzz:
            return [buzz, buzz, buzz, p(300), buzz, buzz, buzz, p(500)]
        case .pulse:
            return [buzz, p(200), buzz, p(200), buzz, p(200), buzz, p(600)]
        case .rise:                                        // soft → chosen strength
            return [50, p(300), 49, p(300), 48, p(300), buzz, buzz]
        case .knock:
            return [buzz, p(120), buzz, p(600), buzz, p(120), buzz, p(600)]
        }
    }

    /// Approximate length of one pass of the pattern, in seconds.
    var patternSeconds: Double {
        effects.reduce(0.0) { t, e in
            if e == 0 { return t }
            if e & 0x80 != 0 { return t + Double(Int(e & 0x7F)) / 100 }
            return t + (e == 15 ? 0.75 : e == 16 ? 1.0 : 0.25)
        }
    }

    /// Pattern repeats needed to fill the whole ringing time.
    /// The band refuses larger repeat counts ("invalid loop count", seen 3 Dec 2026) and keeps ringing for the
    /// set duration anyway, so always use the official app's value.
    var patternLoops: UInt8 { 7 }

    /// Alarm pattern block: effects[8], effect loops u16 (0), pattern loops u8, duration in seconds u8.
    func alarmPattern(loops: UInt8? = nil) -> [UInt8] {
        effects + [0, 0, loops ?? patternLoops, UInt8(max(5, min(250, durationSeconds)))]
    }
}
