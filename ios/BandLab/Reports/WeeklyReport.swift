import Foundation

/// The last 7 nights vs the 7 before: averages, best and worst night, bedtime consistency, workouts and what the
/// morning check-ins say moved recovery. Pure computation from saved nights, cheap enough to run in a view body.
struct WeeklyReport {
    struct Metric: Identifiable {
        var id: String { name }
        let name: String
        let icon: String
        let unit: String
        var decimals = 0
        let now: Double?
        let before: Double?
        let higherIsBetter: Bool?
    }

    struct Highlight {
        let night: Night
        let reasons: [String]
    }

    struct Factor: Identifiable {
        var id: String { question.rawValue }
        let question: JournalQuestion
        let yesAvg: Double
        let noAvg: Double
        let yes: Int
        let no: Int
        var diff: Double { yesAvg - noAvg }
    }

    var thisWeek: [Night] = []
    var lastWeek: [Night] = []
    var metrics: [Metric] = []
    var best: Highlight?
    var worst: Highlight?
    var onsetSD: Double?            // minutes, lower = more consistent
    var onsetSDBefore: Double?
    var workouts = 0
    var workoutStrain = 0.0
    var workoutsBefore = 0
    var workoutStrainBefore = 0.0
    var factors: [Factor] = []
    var checkInsThisWeek = 0

    var recovery: Metric? { metrics.first { $0.name == "Recovery" } }
    var sleepHours: Metric? { metrics.first { $0.name == "Sleep" } }
    var strain: Metric? { metrics.first { $0.name == "Day strain" } }

    static let dayKey: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f }()

    static func make(nights all: [Night], checkIns: [CheckIn], now: Date = Date()) -> WeeklyReport {
        let mains = all.filter { $0.isNap != true }
        let t = Int(now.timeIntervalSince1970)
        var r = WeeklyReport()
        let thisWeek = mains.filter { $0.wake > t - 7 * 86_400 && $0.wake <= t }
        let lastWeek = mains.filter { $0.wake > t - 14 * 86_400 && $0.wake <= t - 7 * 86_400 }
        r.thisWeek = thisWeek
        r.lastWeek = lastWeek
        // the newest night's day is still running: leave it out of day totals (strain, steps, calories, workouts)
        let running = mains.last?.onset
        let doneNow = thisWeek.filter { $0.onset != running }
        let doneBefore = lastWeek.filter { $0.onset != running }

        func avg(_ ns: [Night], _ f: (Night) -> Double?) -> Double? { ClockMath.mean(ns.compactMap(f)) }
        func metric(_ name: String, _ icon: String, _ unit: String, _ decimals: Int, _ better: Bool?,
                    days: Bool = false, _ f: (Night) -> Double?) -> Metric {
            Metric(name: name, icon: icon, unit: unit, decimals: decimals,
                   now: avg(days ? doneNow : thisWeek, f), before: avg(days ? doneBefore : lastWeek, f),
                   higherIsBetter: better)
        }
        r.metrics = [
            metric("Recovery", "heart.circle", "%", 0, true) { $0.recovery },
            metric("HRV", "waveform.path.ecg", "ms", 0, true) { $0.hrv },
            metric("Resting heart rate", "heart", "bpm", 0, false) { $0.rhr },
            metric("Sleep", "bed.double", "h", 1, true) { $0.asleepMin > 0 ? $0.asleepMin / 60 : nil },
            metric("Sleep performance", "moon", "%", 0, true) { $0.sleepPerformance > 0 ? $0.sleepPerformance : nil },
            metric("Restorative sleep", "moon.stars", "%", 0, true) { $0.restorativePct },
            metric("Day strain", "flame", "", 1, nil, days: true) { $0.dayStrain },
            metric("Steps", "figure.walk", "", 0, true, days: true) { $0.steps.map(Double.init) },
            metric("Calories", "bolt", "kcal", 0, nil, days: true) { $0.calories },
        ]

        // best and worst night by recovery, with the biggest reasons
        let scored = r.thisWeek.filter { $0.recovery != nil }
        let answers = Dictionary(checkIns.map { ($0.day, $0) }, uniquingKeysWith: { _, b in b })
        if let b = scored.max(by: { $0.recovery! < $1.recovery! }) {
            r.best = Highlight(night: b, reasons: reasons(b, all: mains, checkIn: answers[dayKey.string(from: b.date)], good: true))
        }
        if scored.count >= 2, let w = scored.min(by: { $0.recovery! < $1.recovery! }) {
            r.worst = Highlight(night: w, reasons: reasons(w, all: mains, checkIn: answers[dayKey.string(from: w.date)], good: false))
        }

        // bedtime consistency: spread of sleep-onset clock times
        r.onsetSD = ClockMath.sd(r.thisWeek.map { ClockMath.sinceNoon($0.onset) })
        r.onsetSDBefore = ClockMath.sd(r.lastWeek.map { ClockMath.sinceNoon($0.onset) })

        let wNow = doneNow.flatMap { $0.workouts ?? [] }, wBefore = doneBefore.flatMap { $0.workouts ?? [] }
        r.workouts = wNow.count
        r.workoutStrain = wNow.map(\.strain).reduce(0, +)
        r.workoutsBefore = wBefore.count
        r.workoutStrainBefore = wBefore.map(\.strain).reduce(0, +)

        // check-ins vs recovery: the answers (about the day before) next to that morning's recovery
        var pairs: [(CheckIn, Double)] = []
        for n in r.thisWeek {
            if let rec = n.recovery, let c = answers[dayKey.string(from: n.date)] { pairs.append((c, rec)) }
        }
        r.checkInsThisWeek = pairs.count
        for q in JournalQuestion.allCases {
            let yes = pairs.filter { $0.0.answers[q.rawValue] == true }.map(\.1)
            let no = pairs.filter { $0.0.answers[q.rawValue] == false }.map(\.1)
            if yes.count >= 2, no.count >= 2, let y = ClockMath.mean(yes), let n = ClockMath.mean(no) {
                r.factors.append(Factor(question: q, yesAvg: y, noAvg: n, yes: yes.count, no: no.count))
            }
        }
        r.factors.sort { abs($0.diff) > abs($1.diff) }
        return r
    }

    /// The biggest contributors, using the same weights as the recovery score (Engine.score): HRV vs your baseline,
    /// sleep performance vs your usual, resting HR vs your usual. Plus check-in answers that usually matter.
    private static func reasons(_ n: Night, all: [Night], checkIn: CheckIn?, good: Bool) -> [String] {
        let prior = all.filter { $0.onset < n.onset }.suffix(30)
        var terms: [(Double, String)] = []
        let hrvs = prior.compactMap(\.hrv)
        if let h = n.hrv, hrvs.count >= 3 {
            let base = exp(hrvs.map { log($0) }.reduce(0, +) / Double(hrvs.count))
            terms.append((2.45494 * log(h / base),
                          String(format: "HRV %.0f ms vs your usual %.0f", h, base)))
        }
        let sps = prior.map(\.sleepPerformance).filter { $0 > 0 }
        if n.sleepPerformance > 0, let spBase = ClockMath.mean(sps) {
            let what = n.sleepPerformance >= spBase ? "Slept well" : "Short of your sleep need"
            terms.append((0.20044 * (n.sleepPerformance - spBase) / 10,
                          "\(what): \(ClockMath.hm(n.asleepMin)) (sleep performance \(Int(n.sleepPerformance.rounded()))%)"))
        }
        let rhrs = prior.compactMap(\.rhr)
        if let rhr = n.rhr, let base = ClockMath.mean(rhrs) {
            terms.append((-0.11481 * (rhr - base),
                          String(format: "Resting HR %.0f vs your usual %.0f", rhr, base)))
        }
        var out = terms.filter { good ? $0.0 > 0.05 : $0.0 < -0.05 }
            .sorted { good ? $0.0 > $1.0 : $0.0 < $1.0 }
            .prefix(2).map(\.1)
        if !good, let c = checkIn {
            let flagged: [JournalQuestion] = [.alcohol, .caffeineLate, .lateMeal, .screensInBed, .stress, .sick, .workout]
            let yes = flagged.filter { c.answers[$0.rawValue] == true }
            if !yes.isEmpty {
                out.append("Check-in: " + yes.map { $0.text.replacingOccurrences(of: "?", with: "") }.joined(separator: ", ").lowercased())
            }
        }
        return out.isEmpty ? ["Close to your usual on HRV, sleep and resting HR"] : out
    }
}
