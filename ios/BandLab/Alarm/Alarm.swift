import Foundation

/// The band's own vibration alarm. The band rings by itself at the set time (even with the phone off);
/// the app re-arms the next occurrence after every ring and every sync.
///
/// Pattern bytes follow the official app's `AlarmHapticsPattern` (wearable5.0 FINDINGS §19): eight waveform
/// effects + loop controls + duration. The effect numbers are haptic-driver effects (click / buzz / pulse at
/// different intensities); a byte with the top bit set is a pause of (value & 0x7F) × 10 ms.
/// These bodies come from static analysis of the official app and are marked experimental until tested on a band.
struct AlarmConfig: Codable, Equatable {
    enum Style: String, Codable, CaseIterable, Identifiable {
        case pulse, buzz, rise, knock, alert
        var id: String { rawValue }
        var name: String {
            switch self {
            case .pulse: return "Pulse"
            case .buzz: return "Buzz"
            case .rise: return "Gentle rise"
            case .knock: return "Knock"
            case .alert: return "Alert"
            }
        }
    }

    enum Strength: Int, Codable, CaseIterable, Identifiable {
        case gentle = 0, medium = 1, strong = 2
        var id: Int { rawValue }
        var name: String { ["Gentle", "Medium", "Strong"][rawValue] }
    }

    var enabled = false
    var hour = 7
    var minute = 0
    var weekdays: Set<Int> = Set(1...7)          // Calendar weekday numbers, 1 = Sunday
    var style: Style = .pulse
    var strength: Strength = .medium
    var durationSeconds = 30

    static var current: AlarmConfig {
        get {
            guard let d = UserDefaults.standard.data(forKey: "alarm"),
                  let a = try? JSONDecoder().decode(AlarmConfig.self, from: d) else { return AlarmConfig() }
            return a
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "alarm") }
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

    /// Eight waveform-effect bytes for the chosen style and strength.
    var effects: [UInt8] {
        let s = strength.rawValue
        let pause = { (ms: Int) -> UInt8 in UInt8(0x80 | min(127, ms / 10)) }
        switch style {
        case .pulse:
            let e: UInt8 = [55, 54, 52][s]               // pulsing medium 60 % / medium 88 % / strong 100 %
            return [e, pause(300), e, pause(300), e, pause(600), e, 0]
        case .buzz:
            let e: UInt8 = [50, 48, 47][s]               // buzz 40 % / 80 % / 100 %
            return [e, e, pause(400), e, e, pause(400), e, 0]
        case .rise:                                       // starts soft, ends at the chosen strength
            let top: UInt8 = [49, 48, 47][s]
            return [51, pause(200), 50, pause(200), 49, pause(200), top, top]
        case .knock:
            let e: UInt8 = [3, 2, 1][s]                   // strong click 30 % / 60 % / 100 %
            return [e, pause(150), e, pause(150), e, pause(700), e, 0]
        case .alert:
            let e: UInt8 = [49, 15, 16][s]               // buzz 60 % / 750 ms alert / 1000 ms alert
            return [e, pause(500), e, pause(500), e, 0, 0, 0]
        }
    }

    /// `AlarmHapticsPattern`: effects[8], effect loops u16 (0), pattern loops u8, duration in seconds u8.
    /// The official app's own alarm uses effects [47, 152], 7 pattern loops, 30 s.
    var alarmPattern: [UInt8] {
        effects + [0, 0, 7, UInt8(max(5, min(120, durationSeconds)))]
    }
}
