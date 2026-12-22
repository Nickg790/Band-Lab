import Foundation
import SwiftUI
import Whoop5Protocol

/// Today so far: strain, calories, steps and heart-rate zones for the current cycle (since you fell asleep last
/// night), recomputed every minute while the app is open.
struct DayLive: Equatable {
    var start: Date
    var strain: Double
    var calories: Double?
    var steps: Int?
    var stepsFromPhone = false      // today's step count came from the iPhone (the band's aren't available)
    var avgHR: Double?
    var maxHR: Double?
    var zoneMinutes: [Double]       // zones 0-5
    var stressNow: Double?
    var stressAverage: Double?
    var highStressMinutes: Int
    var updated: Date
    var workouts: [Workout] = []    // automatically detected workouts so far today
}

final class DayTracker: ObservableObject {
    static let shared = DayTracker()
    @Published private(set) var today: DayLive?
    private var timer: Timer?
    private let work = DispatchQueue(label: "bandlab.today", qos: .utility)

    func start() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func stop() { timer?.invalidate(); timer = nil }

    func refresh() {
        let phoneSteps = Pedometer.shared.stepsToday     // read on the caller (main); used in the merge below
        work.async {
            let now = Int(Date().timeIntervalSince1970)
            let lastNight = Engine.shared.nights.last
            // The cycle starts when you fell asleep last night; with no recent night, the last 24 hours.
            let start = lastNight.map { now - $0.onset < 36 * 3600 ? $0.onset : now - 86_400 } ?? now - 86_400
            let rows = Engine.load(from: start, to: now)
            let minutes = Engine.minutesWithLive(rows, from: start, to: now)
            guard !minutes.isEmpty else { DispatchQueue.main.async { self.today = nil }; return }
            let load = minutes.values.filter { $0 >= 94 }.reduce(0) { $0 + exp(0.065 * ($1 - 100)) }
            let strain = min(21, 0.78115 * pow(load, 0.40855))
            let avg = minutes.values.reduce(0, +) / Double(minutes.count)
            let rest = lastNight?.rhr ?? 55
            let hrMax = Fitness.maxHR(Engine.shared.nights)
            var zones = [Double](repeating: 0, count: 6)
            for hr in minutes.values {
                zones[[40.0, 60, 70, 80, 90].filter { (hr - rest) / (hrMax - rest) * 100 >= $0 }.count] += 1
            }
            let hours = Double(now - start) / 3600
            let stress = Stress.minutes(rows[...], nights: Engine.shared.nights).filter { !$0.active }
            let scored = stress.compactMap(\.value)
            let recentStress = stress.suffix(10).compactMap(\.value).last
            let workouts = WorkoutDetector.detect(minutes: minutes, stepsPerMinute: WorkoutDetector.stepsPerMinute(rows[...]),
                                                  rest: rest, maxHR: hrMax)
            // Steps: the band's own counter when it still reports them (rows present), otherwise the iPhone's.
            let bandSteps = rows.isEmpty ? nil : Engine.steps(rows[...])
            let steps: Int? = (bandSteps == nil && phoneSteps == nil) ? nil : max(bandSteps ?? 0, phoneSteps ?? 0)
            let stepsPhone = (bandSteps ?? 0) == 0 && (phoneSteps ?? 0) > 0
            let day = DayLive(start: Date(timeIntervalSince1970: TimeInterval(start)), strain: strain,
                              calories: Engine.calories(hours: hours, avgHR: avg, strain: strain),
                              steps: steps, stepsFromPhone: stepsPhone, avgHR: avg,
                              maxHR: minutes.values.max(), zoneMinutes: zones,
                              stressNow: recentStress,
                              stressAverage: scored.isEmpty ? nil : scored.reduce(0, +) / Double(scored.count),
                              highStressMinutes: scored.filter { $0 >= 67 }.count, updated: Date(),
                              workouts: workouts)
            DispatchQueue.main.async { self.today = day }
        }
    }
}

/// Strain like WHOOP: a 0-21 logarithmic scale of cardiovascular load, in four bands, with a daily target
/// that depends on how recovered you are.
enum StrainScale {
    static func category(_ s: Double?) -> String {
        guard let s else { return "" }
        switch s {
        case ..<10: return "Light"
        case ..<14: return "Moderate"
        case ..<18: return "High"
        default: return "All out"
        }
    }

    /// Suggested strain range for today from this morning's recovery (a guide, not WHOOP's exact Strain Coach).
    static func target(recovery: Double?) -> ClosedRange<Double>? {
        guard let r = recovery else { return nil }
        if r >= 67 { return 14...18 }
        if r >= 34 { return 10...14 }
        return 0...10
    }

    static let explanation = """
    Strain measures how much your heart worked today, on a 0–21 scale. It grows with every minute your heart rate \
    is raised, and it's logarithmic: going from 18 to 19 takes far more effort than going from 5 to 6.
    Light 0–9 · Moderate 10–13 · High 14–17 · All out 18–21.
    Match it to your recovery: green days can take high strain, red days are for light activity.
    """
}

/// VO2 max: the most oxygen your body can use per minute per kg — the single best number for aerobic fitness.
enum Fitness {
    struct VO2: Equatable {
        var value: Double
        var raw: Double
        var calibrated: Bool
        var category: String
    }

    /// Highest heart rate seen in the last 90 days, if above the age formula (Tanaka: 208 − 0.7 × age).
    static func maxHR(_ nights: [Night]) -> Double {
        let p = Profile.current
        let seen = nights.suffix(90).compactMap(\.maxHR).max() ?? 0
        return max(p.effectiveMaxHR, min(seen, 225))
    }

    /// Passive estimate from overnight resting heart rate, max heart rate, weekly activity, age, sex and BMI:
    /// the average of the heart-rate-ratio method (Uth: 15.3 × HRmax / HRrest) and the non-exercise model
    /// (Jackson: 56.363 + 1.921 × activity − 0.381 × age − 0.754 × BMI + 10.987 × male), then shifted by your
    /// calibration so it starts at a known value (WHOOP's last estimate or a lab test).
    static func vo2(_ nights: [Night]) -> VO2? {
        let p = Profile.current
        let rhrs = nights.suffix(7).compactMap(\.rhr)
        guard rhrs.count >= 2 else { return nil }
        let rhr = rhrs.reduce(0, +) / Double(rhrs.count)
        let uth = 15.3 * maxHR(nights) / rhr
        let recent = nights.suffix(28)
        let weeklyActive = recent.compactMap(\.activeMin).reduce(0, +) / max(1, Double(recent.count) / 7)
        let par: Double = weeklyActive < 10 ? 1 : weeklyActive < 30 ? 2 : weeklyActive < 60 ? 3
            : weeklyActive < 120 ? 4 : weeklyActive < 180 ? 5 : weeklyActive < 300 ? 6 : 7
        let bmi = p.weightKg / pow(p.heightCm / 100, 2)
        let jackson = 56.363 + 1.921 * par - 0.381 * p.age - 0.754 * bmi + (p.isMale ? 10.987 : 0)
        let raw = (uth + jackson) / 2
        let value = raw + (p.vo2Offset ?? 0)
        return VO2(value: value, raw: raw, calibrated: p.vo2Offset != nil, category: category(value, p))
    }

    /// Rough fitness bands for your age and sex (ACSM-style norms).
    static func category(_ v: Double, _ p: Profile) -> String {
        let age = p.age
        let shift = max(0, (age - 25) / 10) * (p.isMale ? 3.5 : 3)
        let cuts = (p.isMale ? [33.0, 37, 42, 46, 52] : [28.0, 32, 37, 41, 46]).map { $0 - shift }
        let names = ["Very poor", "Poor", "Fair", "Good", "Excellent", "Superior"]
        return names[cuts.filter { v >= $0 }.count]
    }

    static let explanation = """
    VO₂ max is the most oxygen your body can take in and use per minute, per kilogram of body weight \
    (mL/kg/min). It is the standard measure of aerobic fitness, and one of the strongest predictors of long-term \
    health: higher is better at every age.

    How Band Lab estimates it: from your overnight resting heart rate, your maximum heart rate, how many minutes a \
    week you spend in heart-rate zones 2–5, plus your age, sex, height and weight. Like WHOOP, it's an estimate \
    (WHOOP quotes ±3–4 against lab tests); calibrating it to a known value (your last WHOOP number or a lab test) \
    makes it track your changes much more closely.

    How to raise it: regular zone-2 cardio (easy pace you can talk at), one or two weekly interval sessions \
    (zones 4–5), and losing body fat all push it up. A falling resting heart rate is usually the first sign.
    """
}
