import Foundation

/// One merged history per morning: band nights first, your WHOOP history for days without a band night.
struct DayRecord {
    var date: Date
    var rhr: Double?
    var hrv: Double?
    var skinTemp: Double?
    var deepPct: Double?
    var performance: Double?
    var fromWhoop: Bool
}

enum BodyHistory {
    static let dayFormat: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f }()

    static func days(nights: [Night], whoop: [WhoopDay]) -> [DayRecord] {
        var out: [String: DayRecord] = [:]
        for d in whoop {
            guard let date = dayFormat.date(from: d.day) else { continue }
            var deep: Double? = nil
            if let dm = d.deepMin, let a = d.asleepMin, a > 120 { deep = dm / a * 100 }
            out[d.day] = DayRecord(date: date, rhr: d.rhr, hrv: d.hrv, skinTemp: d.skinTemp, deepPct: deep,
                                   performance: d.sleepPerformance, fromWhoop: true)
        }
        for n in nights where n.isNap != true {
            var deep: Double? = nil
            if let dm = n.deepMin, n.asleepMin > 120 { deep = dm / n.asleepMin * 100 }
            out[dayFormat.string(from: n.date)] = DayRecord(date: n.date, rhr: n.rhr, hrv: n.hrv, skinTemp: n.skinTempC,
                                                           deepPct: deep, performance: n.sleepPerformance,
                                                           fromWhoop: false)
        }
        return out.values.sorted { $0.date < $1.date }
    }

    static func mean(_ v: [Double]) -> Double? { v.isEmpty ? nil : v.reduce(0, +) / Double(v.count) }
}

// MARK: - Fitness age

/// The age at which an average person of your sex has your VO₂ max (FRIEND registry 50th percentiles,
/// Kaminsky 2015), nudged a little by resting heart rate and HRV. Tracked month by month.
enum FitnessAge {
    private static let menNorm: [(Double, Double)] = [(25, 48.0), (35, 42.4), (45, 37.8), (55, 32.6), (65, 28.2), (75, 24.4)]
    private static let womenNorm: [(Double, Double)] = [(25, 37.6), (35, 30.2), (45, 26.7), (55, 23.4), (65, 20.0), (75, 18.3)]

    /// Age whose average VO₂ max equals `vo2` (straight-line beyond the table ends).
    static func vo2Age(_ vo2: Double, male: Bool) -> Double {
        let t = male ? menNorm : womenNorm
        var i = 0
        while i < t.count - 2 && vo2 < t[i + 1].1 { i += 1 }
        let (a0, v0) = t[i], (a1, v1) = t[i + 1]
        return a0 + (v0 - vo2) / (v0 - v1) * (a1 - a0)
    }

    struct Result {
        var age: Double            // fitness age
        var vo2Part: Double        // age from VO₂ max alone
        var rhrYears: Double       // + older / − younger
        var hrvYears: Double
    }

    static func compute(vo2: Double, rhr: Double?, hrv: Double?, age: Double, male: Bool) -> Result {
        let base = vo2Age(vo2, male: male)
        var rhrYears = 0.0, hrvYears = 0.0
        if let r = rhr { rhrYears = max(-3, min(3, (r - 60) * 0.2)) }
        let hrvNorm = max(15, 65 - 0.9 * (age - 20))
        if let h = hrv { hrvYears = max(-2, min(2, -(h - hrvNorm) / 10)) }
        let total = max(16, min(95, base + rhrYears + hrvYears))
        return Result(age: total, vo2Part: base, rhrYears: rhrYears, hrvYears: hrvYears)
    }

    /// Now, from the app's VO₂ max estimate and the last 30 days of resting HR / HRV.
    static func current(nights: [Night], whoop: [WhoopDay]) -> Result? {
        guard let vo2 = Fitness.vo2(nights)?.value else { return nil }
        let recent = Array(BodyHistory.days(nights: nights, whoop: whoop).suffix(30))
        let p = Profile.current
        return compute(vo2: vo2, rhr: BodyHistory.mean(recent.compactMap(\.rhr)),
                       hrv: BodyHistory.mean(recent.compactMap(\.hrv)), age: p.age, male: p.isMale)
    }

    struct Month: Identifiable {
        var id: Date { date }
        var date: Date
        var age: Double
        var vo2: Double
    }

    /// Monthly fitness age over your whole history (WHOOP + band). VO₂ max per month uses that month's resting HR
    /// with today's max HR, activity, body size and calibration — so it mainly tracks your resting-HR fitness.
    static func history(nights: [Night], whoop: [WhoopDay]) -> [Month] {
        guard let now = Fitness.vo2(nights) else { return [] }
        let p = Profile.current
        let cal = Calendar.current
        let hrMax = Fitness.maxHR(nights)
        let nowRHR = BodyHistory.mean(nights.suffix(7).compactMap(\.rhr)) ?? 60
        let jacksonNow = 2 * now.raw - 15.3 * hrMax / nowRHR          // the non-exercise half at today's age
        let all = BodyHistory.days(nights: nights, whoop: whoop)
        var byMonth: [Date: [DayRecord]] = [:]
        for d in all {
            if let m = cal.date(from: cal.dateComponents([.year, .month], from: d.date)) { byMonth[m, default: []].append(d) }
        }
        var out: [Month] = []
        for (month, days) in byMonth {
            guard days.count >= 10, let rhr = BodyHistory.mean(days.compactMap(\.rhr)) else { continue }
            let yearsAgo = Date().timeIntervalSince(month) / (365.25 * 86_400)
            let ageThen = p.age - yearsAgo
            let jackson = jacksonNow + 0.381 * yearsAgo
            let vo2 = (15.3 * hrMax / rhr + jackson) / 2 + (p.vo2Offset ?? 0)
            let r = compute(vo2: vo2, rhr: rhr, hrv: BodyHistory.mean(days.compactMap(\.hrv)), age: ageThen, male: p.isMale)
            out.append(Month(date: month, age: r.age, vo2: vo2))
        }
        return out.sorted { $0.date < $1.date }
    }

    static let explanation = "Fitness age is the age at which an average person of your sex has your VO₂ max "
        + "(from the FRIEND registry of treadmill tests), nudged up to ±3 years by your resting heart rate and ±2 years "
        + "by your HRV for your age. Below your real age means you're fitter than average for your age. It's built on "
        + "the VO₂ max estimate — watch the trend over months more than the exact number."
}

// MARK: - Room check

/// Does a warm night cost YOU sleep? Uses skin temperature vs your previous 30 nights (warmer than usual skin
/// while your resting HR is normal usually means a warm room or heavy bedding) and compares your deep sleep and
/// sleep performance on your warmest third of nights vs your coolest third — WHOOP history included.
enum RoomCheck {
    struct Finding {
        var nights: Int
        var deepWarm: Double
        var deepCool: Double
        var perfWarm: Double
        var perfCool: Double
        var heatHurts: Bool { deepCool - deepWarm >= 2 || perfCool - perfWarm >= 3 }
    }

    enum Verdict { case warm, warmAndRHRUp, cool, normal }

    struct Dev {
        var day: DayRecord
        var temp: Double        // °C vs previous 30
        var rhrUp: Double?      // bpm vs previous 30
    }

    /// Skin-temperature deviation of each day vs its previous 30 (needs 7).
    static func deviations(_ days: [DayRecord]) -> [Dev] {
        var out: [Dev] = []
        var temps: [Double] = [], rhrs: [Double] = []
        for d in days {
            if let t = d.skinTemp {
                if temps.count >= 7 {
                    let base = BodyHistory.mean(Array(temps.suffix(30))) ?? t
                    var up: Double? = nil
                    if let r = d.rhr, let rb = BodyHistory.mean(Array(rhrs.suffix(30))) { up = r - rb }
                    out.append(Dev(day: d, temp: t - base, rhrUp: up))
                }
                temps.append(t)
            }
            if let r = d.rhr { rhrs.append(r) }
        }
        return out
    }

    static func finding(nights: [Night], whoop: [WhoopDay]) -> Finding? {
        let dev = deviations(BodyHistory.days(nights: nights, whoop: whoop)).filter { $0.day.deepPct != nil }
        guard dev.count >= 30 else { return nil }
        let sorted = dev.sorted { $0.temp < $1.temp }
        let third = sorted.count / 3
        let cool = Array(sorted.prefix(third)), warm = Array(sorted.suffix(third))
        func avg(_ s: [Dev], _ k: KeyPath<DayRecord, Double?>) -> Double {
            BodyHistory.mean(s.compactMap { $0.day[keyPath: k] }) ?? 0
        }
        return Finding(nights: dev.count, deepWarm: avg(warm, \.deepPct), deepCool: avg(cool, \.deepPct),
                       perfWarm: avg(warm, \.performance), perfCool: avg(cool, \.performance))
    }

    /// The latest band night: (deviation °C, verdict).
    static func lastNight(nights: [Night], whoop: [WhoopDay]) -> (Double, Verdict)? {
        guard let last = deviations(BodyHistory.days(nights: nights, whoop: whoop)).last, !last.day.fromWhoop else { return nil }
        if last.temp >= 0.5 { return (last.temp, (last.rhrUp ?? 0) >= 3 ? .warmAndRHRUp : .warm) }
        if last.temp <= -0.5 { return (last.temp, .cool) }
        return (last.temp, .normal)
    }

    static func lastNightText(_ dev: Double, _ v: Verdict) -> String {
        switch v {
        case .warm:
            return String(format: "Warm night: skin %+.1f °C vs usual with a normal resting HR — likely a warm room or heavy covers.", dev)
        case .warmAndRHRUp:
            return String(format: "Skin %+.1f °C vs usual, but resting HR is up too — more likely illness, alcohol or a late workout than the room.", dev)
        case .cool:
            return String(format: "Cool night: skin %+.1f °C vs usual.", dev)
        case .normal:
            return String(format: "Normal temperature night (skin %+.1f °C vs usual).", dev)
        }
    }

    static func findingText(_ f: Finding) -> String {
        let base = String(format: "Your warmest nights vs coolest (%d nights): deep sleep %.0f%% vs %.0f%%, sleep performance %.0f vs %.0f.",
                          f.nights, f.deepWarm, f.deepCool, f.perfWarm, f.perfCool)
        if f.heatHurts {
            return base + " Heat costs you sleep — keep the room cool (about 16–19 °C / 60–67 °F) and bedding light."
        }
        return base + " So far warm nights haven't hurt your sleep much."
    }
}
