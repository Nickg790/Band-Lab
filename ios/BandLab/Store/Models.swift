import Foundation

/// One night + the day that follows it (a "cycle": sleep onset to the next sleep onset).
struct Night: Codable, Identifiable, Equatable {
    var id: Int { onset }
    var onset: Int                 // unix s, WHOOP-aligned (band onset minus ~14 min)
    var wake: Int
    var inBedMin: Double
    var asleepMin: Double
    var hrv: Double?               // ms, median of 5-min RMSSDs
    var rhr: Double?               // bpm, WHOOP scale
    var respRate: Double?          // breaths/min
    var skinTempC: Double?
    var skinTempDev: Double?       // vs previous nights
    var spo2: Double?
    var sleepNeedMin: Double
    var sleepPerformance: Double   // 0-100
    var recovery: Double?          // 0-100
    var dayStrain: Double?         // 0-21, the cycle that starts at this night's onset
    var calories: Double?          // kcal for the cycle
    var source: String             // "band" (full history) or "hr" (standard heart-rate stream only)
    var steps: Int? = nil
    var avgHR: Double? = nil       // cycle average heart rate
    var maxHR: Double? = nil       // cycle peak (1-minute) heart rate
    var activeMin: Double? = nil   // minutes at 60 %+ of heart-rate reserve (zones 2-5)
    var isNap: Bool? = nil         // daytime sleep under 3 h: shown as a nap, never starts a new day

    var efficiency: Double? { inBedMin > 0 ? min(100, asleepMin / inBedMin * 100) : nil }

    var date: Date { Date(timeIntervalSince1970: TimeInterval(wake)) }
}

/// Morning check-in: how you feel plus a few journal questions. Trains our own recovery score.
struct CheckIn: Codable, Equatable {
    var day: String                // yyyy-MM-dd of the morning
    var feel: Int                  // 1-10
    var answers: [String: Bool]    // question id -> yes/no, about the previous day
}

/// One day from an imported WHOOP export (baselines + long-term trends).
struct WhoopDay: Codable, Equatable {
    var day: String
    var recovery: Double?
    var hrv: Double?
    var rhr: Double?
    var sleepPerformance: Double?
    var asleepMin: Double?
    var strain: Double?
    var calories: Double?
}

enum JournalQuestion: String, CaseIterable, Identifiable {
    case alcohol, caffeineLate, hydrated, lateMeal, screensInBed, workout, stress, sick
    var id: String { rawValue }
    var text: String {
        switch self {
        case .alcohol: return "Alcohol yesterday?"
        case .caffeineLate: return "Caffeine after 2 pm?"
        case .hydrated: return "Drank enough water?"
        case .lateMeal: return "Ate within 2 h of bed?"
        case .screensInBed: return "Screens in bed?"
        case .workout: return "Trained hard?"
        case .stress: return "Stressful day?"
        case .sick: return "Feeling sick?"
        }
    }
}

/// Body profile for calories and heart-rate zones. Stored in UserDefaults.
struct Profile: Codable, Equatable {
    var birthDate: Date = Calendar.current.date(from: DateComponents(year: 2000, month: 1, day: 1))!
    var isMale = true
    var heightCm = 180.0
    var weightKg = 80.0
    var maxHR: Double?             // learned from data when nil
    var vo2Anchor: Double?         // a known VO2 max (WHOOP's last value or a lab test) to calibrate against
    var vo2Offset: Double?         // anchor minus our raw estimate at the time it was set

    var age: Double { Date().timeIntervalSince(birthDate) / (365.25 * 86_400) }
    var effectiveMaxHR: Double { maxHR ?? (208 - 0.7 * age) }   // Tanaka

    /// Mifflin-St Jeor resting energy, kcal/day.
    var bmr: Double { 10 * weightKg + 6.25 * heightCm - 5 * age + (isMale ? 5 : -161) }

    static var current: Profile {
        get {
            guard let d = UserDefaults.standard.data(forKey: "profile"),
                  let p = try? JSONDecoder().decode(Profile.self, from: d) else { return Profile() }
            return p
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "profile") }
    }
}

enum Settings {
    static var rawRetentionDays: Int {
        get { let v = UserDefaults.standard.integer(forKey: "rawDays2"); return v == 0 ? 14 : v }
        set { UserDefaults.standard.set(newValue, forKey: "rawDays2") }
    }
}
