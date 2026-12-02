import Foundation
import Whoop5Protocol

/// Early-warning signs that the body may be fighting something: tonight vs the previous 30 nights.
/// Rule of thumb only (skin temperature, resting heart rate and breathing rate rising together often precede
/// feeling ill) — never a diagnosis.
enum Illness {
    static let tempRise = 0.5       // °C above the 30-night average (Night.skinTempDev)
    static let rhrRise = 3.0        // bpm above the 30-night average
    static let respRise = 1.0       // breaths/min above the 30-night average

    struct Check: Equatable {
        var tempDev: Double?
        var rhrDelta: Double?
        var respDelta: Double?
        var available: Int          // how many of the three could be compared
        var signs: Int              // how many are above their threshold
    }

    /// Needs at least 3 earlier nights with a value for a measure to compare it; nil with fewer than 2 measures.
    static func check(_ n: Night, prior: [Night]) -> Check? {
        let recent = prior.suffix(30)
        func delta(_ v: Double?, _ key: KeyPath<Night, Double?>) -> Double? {
            let base = recent.compactMap { $0[keyPath: key] }
            guard let v, base.count >= 3 else { return nil }
            return v - base.reduce(0, +) / Double(base.count)
        }
        let rhr = delta(n.rhr, \.rhr), resp = delta(n.respRate, \.respRate), temp = n.skinTempDev
        let values = [temp, rhr, resp]
        let available = values.compactMap { $0 }.count
        guard available >= 2 else { return nil }
        let signs = [(temp ?? 0) >= tempRise, (rhr ?? 0) >= rhrRise, (resp ?? 0) >= respRise].filter { $0 }.count
        return Check(tempDev: temp, rhrDelta: rhr, respDelta: resp, available: available, signs: signs)
    }

    static func title(_ signs: Int) -> String {
        signs >= 3 ? "Strong warning: your body may be fighting something" : "Watch: your body may be fighting something"
    }

    static func advice(_ signs: Int) -> String {
        (signs >= 3
            ? "All three signs are up together: skin temperature, resting heart rate and breathing rate. Take it easy today, rest and hydrate."
            : "Two of three signs are up vs your last 30 nights. Consider a lighter day, extra rest and fluids.")
            + " This is not a diagnosis — if you feel unwell, see a doctor."
    }
}

/// Overnight breathing-dip check from the band's blood-oxygen readings (30 s every ~20 min while asleep).
enum BreathingDips {
    /// (readings, dips): a dip is a reading below 90 % or at least 3 points below the night's median.
    static func count(_ windows: [Whoop5Experimental.SpO2Window]) -> (readings: Int, dips: Int)? {
        let values = windows.compactMap(\.spo2Percent)
        guard !values.isEmpty else { return nil }
        let median = SleepStages.median(values) ?? 100
        return (values.count, values.filter { $0 < 90 || $0 <= median - 3 }.count)
    }

    static let note = "Informational, not a diagnosis. The band only checks blood oxygen for 30 s about every 20 minutes. "
        + "Occasional dips are common; frequent dips night after night are worth mentioning to a doctor."
}

/// Automatic workout detection: periods of >= 10 minutes where >= 70 % of minutes have heart rate at >= 50 % of
/// heart-rate reserve (rest = the night's resting HR, max = Fitness.maxHR), merging gaps of <= 3 minutes.
enum WorkoutDetector {
    static let reserveFrac = 0.5
    static let minMinutes = 10
    static let hotShare = 0.7
    static let maxGapMin = 3

    /// - Parameters:
    ///   - minutes: per-minute mean heart rate keyed by unix minute (Engine.perMinuteHR)
    ///   - stepsPerMinute: step-counter increments keyed by unix minute (may be empty)
    static func detect(minutes: [Int: Double], stepsPerMinute: [Int: Int], rest: Double, maxHR: Double) -> [Workout] {
        let range = max(20, maxHR - rest)
        let hot = minutes.filter { ($0.value - rest) / range >= reserveFrac }.keys.sorted()
        guard !hot.isEmpty else { return [] }
        // runs of hot minutes joined across gaps of at most 3 minutes
        var groups: [[Int]] = [[hot[0]]]
        for m in hot.dropFirst() {
            if m - groups[groups.count - 1].last! - 1 <= maxGapMin { groups[groups.count - 1].append(m) } else { groups.append([m]) }
        }
        var out: [Workout] = []
        for g in groups { for seg in split(g) { out.append(summary(seg, minutes, stepsPerMinute, rest, range)) } }
        return out.sorted { $0.start < $1.start }
    }

    /// Keeps a group if it lasts >= 10 min with >= 70 % hot minutes; otherwise splits it at its largest gap.
    private static func split(_ g: [Int]) -> [[Int]] {
        guard let first = g.first, let last = g.last, last - first + 1 >= minMinutes else { return [] }
        if Double(g.count) / Double(last - first + 1) >= hotShare { return [g] }
        var cut = 1, widest = -1
        for i in 1..<g.count where g[i] - g[i - 1] > widest { widest = g[i] - g[i - 1]; cut = i }
        return split(Array(g[..<cut])) + split(Array(g[cut...]))
    }

    private static func summary(_ hot: [Int], _ minutes: [Int: Double], _ steps: [Int: Int], _ rest: Double,
                                _ range: Double) -> Workout {
        let span = hot.first!...hot.last!
        let hrs = span.compactMap { minutes[$0] }
        let avg = hrs.reduce(0, +) / Double(max(1, hrs.count))
        // strain: the day-strain formula over this period's minutes
        let load = hrs.filter { $0 >= 94 }.reduce(0) { $0 + exp(0.065 * ($1 - 100)) }
        let strain = min(21, 0.78115 * pow(load, 0.40855))
        var zones = [Double](repeating: 0, count: 6)
        for hr in hrs { zones[[40.0, 60, 70, 80, 90].filter { (hr - rest) / range * 100 >= $0 }.count] += 1 }
        let stepTotal = steps.isEmpty ? nil : span.reduce(0) { $0 + (steps[$1] ?? 0) }
        let minutesLong = Double(span.count)
        let cadence = Double(stepTotal ?? 0) / minutesLong          // steps per minute
        let reserve = (avg - rest) / range
        let kind = cadence >= 130 && reserve >= 0.55 ? "Run" : cadence >= 60 && cadence < 130 && reserve < 0.65 ? "Walk" : "Activity"
        return Workout(start: span.lowerBound * 60, end: (span.upperBound + 1) * 60, strain: strain,
                       calories: Engine.calories(hours: minutesLong / 60, avgHR: avg, strain: strain),
                       avgHR: avg, maxHR: hrs.max() ?? avg, zoneMinutes: zones, steps: stepTotal, kind: kind)
    }

    /// Step-counter increments per unix minute (same rule as Engine.steps: forward steps under 400).
    static func stepsPerMinute(_ rows: ArraySlice<(RecordHeader, R18)>) -> [Int: Int] {
        var out: [Int: Int] = [:], prev: Int? = nil
        for (h, r) in rows {
            let c = Int(r.stepCounter)
            if let p = prev, c > p, c - p < 400 { out[Int(h.unix) / 60, default: 0] += c - p }
            prev = c
        }
        return out
    }
}
