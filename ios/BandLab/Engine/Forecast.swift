import Foundation

/// Forecasts, all fitted on your own history (WHOOP export + band nights) in the PC lab (lab/forecast_fit.py):
///  - Getting-sick risk in the next 1-3 days (a small logistic model on resting HR, HRV, skin temp and breathing
///    rate vs your 60-day medians, and how they moved over the last 2 days).
///  - "What if" tomorrow's recovery, from the recovery model in Engine.swift with planned sleep, bedtime, alcohol
///    and today's strain.
///  - A 7-day projection of recovery and sleep debt for a planned amount of sleep.
/// These are estimates with honest error bars, not predictions you should bet on.
enum Forecast {
    struct Day {
        var day: String
        var rhr: Double?
        var hrv: Double?
        var skin: Double?
        var resp: Double?
        var band: Bool
    }

    /// One value per day: imported WHOOP days, band nights on top (same day → band wins). Oldest first.
    static func series(nights: [Night] = Engine.shared.nights, whoop: [WhoopDay] = Engine.shared.whoopDays) -> [Day] {
        var map: [String: Day] = [:]
        for w in whoop { map[w.day] = Day(day: w.day, rhr: w.rhr, hrv: w.hrv, skin: w.skinTemp, resp: w.respRate, band: false) }
        for n in nights where n.isNap != true {
            let d = SexSession.dayString(n.date)
            map[d] = Day(day: d, rhr: n.rhr, hrv: n.hrv, skin: n.skinTempC, resp: n.respRate, band: true)
        }
        return map.values.sorted { $0.day < $1.day }
    }

    // MARK: getting sick

    // Fitted on the WHOOP history: features standardised with mu / sd, weights intercept first.
    static let mu: [Double] = [0.1483, -0.0068, -0.0565, -0.036, -0.3634, 0.0156]
    static let sd: [Double] = [3.3858, 0.17, 0.5161, 0.6418, 4.7346, 0.2314]
    static let w: [Double] = [-0.3748, 0.7241, -0.0669, -0.1047, -0.7378, -0.4864, 0.4254]
    /// Score bands and how often an illness really started within 3 days in each (the score itself is not a chance).
    static let bands: [(upTo: Double, chance: Double, name: String)] = [(0.31, 0.006, "Low"), (0.48, 0.029, "Normal"), (2, 0.105, "Raised")]
    /// Your past episodes (2+ days with resting HR ≥ +6 bpm AND HRV ≤ 75 % of usual): typical length and range.
    static let episodeMedianDays = 3
    static let episodeRange = 2...7
    static let modelAUC = 0.63          // on held-out later data (0.5 = coin flip, 1 = perfect)

    struct Deviation { var rhr: Double?; var hrv: Double?; var skin: Double?; var resp: Double? }

    static func median(_ v: [Double]) -> Double? {
        guard v.count >= 10 else { return nil }
        let s = v.sorted(); return s[s.count / 2]
    }

    /// Today's numbers (index i) vs the median of the 60 days before it.
    static func deviation(_ s: [Day], _ i: Int) -> Deviation {
        let win = s[max(0, i - 60)..<i]
        let d = s[i]
        var out = Deviation()
        if let v = d.rhr, let b = median(win.compactMap(\.rhr)) { out.rhr = v - b }
        if let v = d.hrv, v > 0, let b = median(win.compactMap(\.hrv)), b > 0 { out.hrv = log(v / b) }
        // Skin temp: band and WHOOP read differently, so only compare with the same source.
        if let v = d.skin, let b = median(win.filter { $0.band == d.band }.compactMap(\.skin)) { out.skin = v - b }
        if let v = d.resp, let b = median(win.compactMap(\.resp)) { out.resp = v - b }
        return out
    }

    static func isSickDay(_ d: Deviation) -> Bool {
        (d.rhr ?? 0) >= 6 && (d.hrv ?? 0) <= log(0.75)
    }

    struct Illness {
        var score: Double
        var band: Int                // 0 low, 1 normal, 2 raised
        var chance: Double           // how often an illness really started within 3 days at this level
        var sickNowDays: Int         // > 0: today already looks like an illness day (and for how many days)
        var today: Deviation
        var day: String
    }

    static func illness(_ s: [Day] = series()) -> Illness? {
        guard s.count >= 15 else { return nil }
        let i = s.count - 1
        let d0 = deviation(s, i)
        guard d0.rhr != nil || d0.hrv != nil else { return nil }
        let d2 = deviation(s, i - 2)
        let r0: Double = d0.rhr ?? 0, h0: Double = d0.hrv ?? 0
        let r2: Double = d2.rhr ?? 0, h2: Double = d2.hrv ?? 0
        let x: [Double] = [r0, h0, d0.skin ?? 0, d0.resp ?? 0, r0 - r2, h0 - h2]
        var z = w[0]
        for j in 0..<6 { z += w[j + 1] * (x[j] - mu[j]) / sd[j] }
        let p = 1 / (1 + exp(-z))
        let b = bands.firstIndex { p < $0.upTo } ?? 2
        // How many of the last days look like an illness day (a 1-day gap is allowed).
        var run = 0, k = i, gap = 0
        while k >= max(0, i - 14) {
            if isSickDay(deviation(s, k)) { run += 1; gap = 0 } else { gap += 1; if gap > 1 || run == 0 { break } }
            k -= 1
        }
        return Illness(score: p, band: b, chance: bands[b].chance, sickNowDays: run, today: d0, day: s[i].day)
    }

    // MARK: recovery what-if

    struct Usual { var hrv: Double; var rhr: Double?; var perf: Double?; var resp: Double?; var hrvTrend: Double }

    static func usual(nights: [Night] = Engine.shared.nights, whoop: [WhoopDay] = Engine.shared.whoopDays) -> Usual? {
        let w = Array(whoop.suffix(60)), b = Array(nights.filter { $0.isNap != true }.suffix(60))
        func med(_ x: [Double?], _ y: [Double?]) -> Double? {
            let v = Array((x.compactMap { $0 } + y.compactMap { $0 }).suffix(60)).sorted()
            return v.count >= 3 ? v[v.count / 2] : nil
        }
        guard let hb = med(w.map(\.hrv), b.map(\.hrv)), hb > 0 else { return nil }
        let s = series(nights: nights, whoop: whoop)
        let last7 = s.suffix(7).compactMap(\.hrv).sorted()
        let trend = last7.count >= 3 ? last7[last7.count / 2] / hb : 1
        return Usual(hrv: hb, rhr: med(w.map(\.rhr), b.map(\.rhr)),
                     perf: med(w.map(\.sleepPerformance), b.map { $0.sleepPerformance > 0 ? $0.sleepPerformance : nil }),
                     resp: med(w.map(\.respRate), b.map(\.respRate)), hrvTrend: trend)
    }

    /// HRV / resting-HR change the morning after drinking: yours from check-ins when there are enough, else typical.
    static func alcoholEffect(nights: [Night] = Engine.shared.nights) -> (logHRV: Double, rhr: Double, personal: Bool) {
        let checks = Store.shared.checkIns()
        let byDay = Dictionary(nights.map { (SexSession.dayString($0.date), $0) }, uniquingKeysWith: { a, _ in a })
        var yes: [(Double, Double)] = [], no: [(Double, Double)] = []
        for c in checks {
            guard let a = c.answers[JournalQuestion.alcohol.rawValue], let n = byDay[c.day], let h = n.hrv, h > 0, let r = n.rhr else { continue }
            if a { yes.append((log(h), r)) } else { no.append((log(h), r)) }
        }
        if yes.count >= 4, no.count >= 6 {
            func mean(_ v: [Double]) -> Double { v.reduce(0, +) / Double(max(1, v.count)) }
            let dh: Double = mean(yes.map { $0.0 }) - mean(no.map { $0.0 })
            let dr: Double = mean(yes.map { $0.1 }) - mean(no.map { $0.1 })
            return (min(0.05, dh), max(-1, dr), true)
        }
        return (log(0.85), 3, false)
    }

    struct Plan { var sleepHours: Double; var alcohol: Bool; var bedLateHours: Double; var strain: Double }

    struct Outcome { var recovery: Double; var sleepPerf: Double; var need: Double; var hrv: Double }

    /// Recovery the morning after a planned night. `trendDays` = how far ahead (the recent HRV trend fades).
    static func recovery(_ p: Plan, usual u: Usual, debtMin: Double, trendDays: Int = 1,
                         alcohol a: (logHRV: Double, rhr: Double, personal: Bool)) -> Outcome {
        let stored = UserDefaults.standard.double(forKey: "sleepBaselineMin")
        let base = stored > 0 ? stored : Engine.baseNeedMin
        let need = base + debtMin + Engine.strainNeedMin(max(0, p.strain))
        let consistency = max(30, Engine.usualConsistency - 10 * max(0, p.bedLateHours))
        let perf = Engine.sleepPerformance(asleep: p.sleepHours * 60, need: need, consistency: consistency)
        var logH = 0.5 * pow(0.7, Double(trendDays - 1)) * log(max(0.5, min(1.5, u.hrvTrend)))
        var dr = 0.0
        if p.alcohol { logH += a.logHRV; dr += a.rhr }
        // Short sleep also nudges HRV down a little (assumed -3 % per hour under 7 h).
        logH += -0.03 * max(0, 7 - p.sleepHours)
        var z = 0.6019 + 3.9367 * logH - 0.0090 * dr
        if let pb = u.perf { z += 0.3339 * (perf - pb) / 10 }
        return Outcome(recovery: 100 / (1 + exp(-z)), sleepPerf: perf, need: need, hrv: u.hrv * exp(logH))
    }

    /// Recovery error of the recovery model on your WHOOP history (mean absolute error, points).
    static let recoveryMAE = 7.0

    struct WeekDay { var day: Int; var recovery: Double; var debt: Double }

    /// Seven mornings ahead with the same plan every night.
    static func week(_ p: Plan, usual u: Usual, startDebt: Double,
                     alcohol a: (logHRV: Double, rhr: Double, personal: Bool)) -> [WeekDay] {
        var debt = startDebt
        var out: [WeekDay] = []
        for d in 1...7 {
            let o = recovery(p, usual: u, debtMin: debt, trendDays: d, alcohol: a)
            out.append(WeekDay(day: d, recovery: o.recovery, debt: debt))
            debt = min(128, max(0, 0.5 * (o.need - p.sleepHours * 60)))
        }
        return out
    }
}
