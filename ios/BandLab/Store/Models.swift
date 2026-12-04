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

    // Sleep stages: an ESTIMATE from heart rate, HRV and movement (Engine/SleepStages.swift). The stage shares of
    // the asleep epochs are applied to asleepMin, so light + deep + REM = asleepMin and awake = inBed - asleep.
    var lightMin: Double? = nil
    var deepMin: Double? = nil
    var remMin: Double? = nil
    var awakeMin: Double? = nil
    var restorativePct: Double? = nil   // (deep + REM) / asleep, 0-100
    var hypnoStart: Int? = nil          // unix s of the first hypnogram epoch (band-detected onset)
    var hypnogram: [UInt8]? = nil       // run-length pairs: stage (0 awake, 1 light, 2 deep, 3 REM), 30-s epochs

    // Early-warning signs vs the previous 30 nights (Engine/Insights.swift): how many of skin temp >= +0.5 °C,
    // resting HR >= +3 bpm, respiratory rate >= +1 /min. Not a diagnosis.
    var illnessSigns: Int? = nil
    // Overnight blood-oxygen readings (~30 s every ~20 min asleep) and how many dipped (< 90 % or >= 3 points
    // below the night's median). Informational only.
    var spo2Readings: Int? = nil
    var spo2Dips: Int? = nil
    // Irregular-rhythm screen (Engine/Rhythm.swift): minutes checked while asleep and still, and minutes of sustained
    // irregular rhythm. A heads-up only, not a diagnosis.
    var rhythmCheckedMin: Double? = nil
    var irregularMin: Double? = nil
    // Sleep position (Engine/SleepBody.swift): turns, per-epoch position (needs calibration), minutes per position,
    // blood-oxygen dips per position. Restlessness: movement bursts and minutes with movement.
    var positionTurns: Int? = nil
    var positionStart: Int? = nil
    var positionTimeline: [UInt8]? = nil
    var positionMinutes: [String: Double]? = nil
    var dipsByPosition: [String: Int]? = nil
    var movementBursts: Int? = nil
    var restlessMin: Double? = nil
    // Morning stand-up test: heart rate lying still before getting up, and the peak in the first minute after.
    var standAt: Int? = nil
    var standBaseline: Double? = nil
    var standPeak: Double? = nil
    var standSecondsToPeak: Int? = nil
    var standRise: Double? { if let p = standPeak, let b = standBaseline { return p - b } else { return nil } }
    var restlessPct: Double? { if let r = restlessMin, asleepMin > 0 { return min(100, r / inBedMin * 100) } else { return nil } }

    /// Automatically detected workouts in this cycle (sleep onset to the next sleep onset).
    var workouts: [Workout]? = nil

    var efficiency: Double? { inBedMin > 0 ? min(100, asleepMin / inBedMin * 100) : nil }

    var date: Date { Date(timeIntervalSince1970: TimeInterval(wake)) }
}

/// An automatically detected workout: >= 10 min where >= 70 % of minutes are at >= 50 % of heart-rate reserve.
struct Workout: Codable, Identifiable, Equatable {
    var id: Int { start }
    var start: Int                 // unix s (start of the first minute)
    var end: Int                   // unix s (end of the last minute)
    var strain: Double             // 0-21, same formula as day strain, over this period only
    var calories: Double?
    var avgHR: Double
    var maxHR: Double
    var zoneMinutes: [Double]      // zones 0-5, like the day's zones
    var steps: Int?
    var kind: String               // "Walk", "Run" or "Activity" (a guess from step rate and heart rate)

    var durationMin: Double { Double(end - start) / 60 }
    var startDate: Date { Date(timeIntervalSince1970: TimeInterval(start)) }
    var icon: String { kind == "Walk" ? "figure.walk" : kind == "Run" ? "figure.run" : "figure.mixed.cardio" }
}

/// Morning check-in: how you feel plus a few journal questions. Trains our own recovery score.
struct CheckIn: Codable, Equatable {
    var day: String                // yyyy-MM-dd of the morning
    var feel: Int                  // 1-10
    var answers: [String: Bool]    // question id -> yes/no, about the previous day
    var drive: Int? = nil          // sex drive 1-5 this morning (optional)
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
    // added Dec 2026 (optional, so older saved days still decode)
    var skinTemp: Double? = nil
    var spo2: Double? = nil
    var maxHR: Double? = nil
    var avgHR: Double? = nil
    var respRate: Double? = nil
    var inBedMin: Double? = nil
    var lightMin: Double? = nil
    var deepMin: Double? = nil
    var remMin: Double? = nil
    var awakeMin: Double? = nil
}

enum JournalQuestion: String, CaseIterable, Identifiable {
    case alcohol, caffeineLate, hydrated, lateMeal, screensInBed, workout, stress, sick, sex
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
        case .sex: return "Sex yesterday?"
        }
    }
    /// Short label for insight lists.
    var short: String {
        switch self {
        case .alcohol: return "Alcohol"
        case .caffeineLate: return "Late caffeine"
        case .hydrated: return "Enough water"
        case .lateMeal: return "Late meal"
        case .screensInBed: return "Screens in bed"
        case .workout: return "Hard training"
        case .stress: return "Stressful day"
        case .sick: return "Feeling sick"
        case .sex: return "Sex"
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
