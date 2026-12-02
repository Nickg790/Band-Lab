import Foundation
import SwiftUI
import Whoop5Protocol

extension Notification.Name {
    /// Posted (on the main queue) after the daytime baseline has been recomputed.
    static let baselinesUpdated = Notification.Name("baselinesUpdated")
}

/// "Your usual": the ONE place every color / arrow / "vs usual" comparison in the app gets its baseline from.
/// Like WHOOP, everything is compared with your daily averages, never with the same time of day:
///  - nightly metrics (HRV, resting HR, breathing, skin temp, SpO2, sleep, recovery …): average of the last 30 days,
///    band nights first, imported WHOOP days where there is no band night; with fewer than 7 recent values the
///    WHOOP long-term average (all imported days) is used instead;
///  - daily totals (calories, steps, day strain): your usual FULL day = average of the last 30 completed days;
///  - live / daytime values (heart rate, HRV, breathing, skin temp, movement, stress while awake): your daytime
///    average over the last 14 days of raw band data, awake and not exercising (see `Daytime`).
enum Baselines {
    static let windowDays = 30
    static let minRecent = 7

    /// A usual value and where it came from (shown next to it, so it's clear what the comparison is against).
    struct Usual: Equatable {
        var value: Double
        var count: Int          // number of days that went into it
        var longTerm: Bool      // true = WHOOP long-term average (fewer than 7 recent days)
        var label: String { longTerm ? "WHOOP avg" : "30-day avg" }
    }

    // MARK: nightly metrics

    enum Nightly {
        case hrv, rhr, respRate, skinTemp, spo2, sleepHours, sleepPerformance, recovery, restorative, efficiency
        case inBedHours, lightMin, deepMin, remMin, awakeMin

        var band: (Night) -> Double? {
            switch self {
            case .hrv: return { $0.hrv }
            case .rhr: return { $0.rhr }
            case .respRate: return { $0.respRate }
            case .skinTemp: return { $0.skinTempC }
            case .spo2: return { $0.spo2 }
            case .sleepHours: return { $0.asleepMin > 0 ? $0.asleepMin / 60 : nil }
            case .sleepPerformance: return { $0.sleepPerformance > 0 ? $0.sleepPerformance : nil }
            case .recovery: return { $0.recovery }
            case .restorative: return { $0.restorativePct }
            case .efficiency: return { $0.efficiency }
            case .inBedHours: return { $0.inBedMin > 0 ? $0.inBedMin / 60 : nil }
            case .lightMin: return { $0.lightMin }
            case .deepMin: return { $0.deepMin }
            case .remMin: return { $0.remMin }
            case .awakeMin: return { $0.awakeMin }
            }
        }

        /// The same value from an imported WHOOP day (nil = the WHOOP export doesn't carry it).
        var whoop: ((WhoopDay) -> Double?)? {
            switch self {
            case .hrv: return { $0.hrv }
            case .rhr: return { $0.rhr }
            case .respRate: return { $0.respRate }
            case .skinTemp: return { $0.skinTemp }
            case .spo2: return { $0.spo2 }
            case .sleepHours: return { d in d.asleepMin.flatMap { $0 > 0 ? $0 / 60 : nil } }
            case .sleepPerformance: return { $0.sleepPerformance }
            case .recovery: return { $0.recovery }
            case .restorative:
                // (deep + REM) / asleep, the same definition as the band nights
                return { d in
                    guard let deep = d.deepMin, let rem = d.remMin, let asleep = d.asleepMin, asleep > 0 else { return nil }
                    return (deep + rem) / asleep * 100
                }
            case .efficiency:
                return { d in
                    guard let asleep = d.asleepMin, let bed = d.inBedMin, bed > 0 else { return nil }
                    return min(100, asleep / bed * 100)
                }
            case .inBedHours: return { d in d.inBedMin.flatMap { $0 > 0 ? $0 / 60 : nil } }
            case .lightMin: return { $0.lightMin }
            case .deepMin: return { $0.deepMin }
            case .remMin: return { $0.remMin }
            case .awakeMin: return { $0.awakeMin }
            }
        }
    }

    /// Usual value of a nightly metric for the night that ends on `reference`'s morning (that night itself excluded).
    static func nightly(_ m: Nightly, before reference: Date = Date(),
                        nights: [Night] = Engine.shared.nights, whoop: [WhoopDay] = Engine.shared.whoopDays) -> Usual? {
        let get = m.band
        let band = nights.compactMap { n -> (String, Double)? in get(n).map { (key(n.date), $0) } }
        var fromWhoop: [(String, Double)] = []
        if let w = m.whoop {
            fromWhoop = whoop.compactMap { d -> (String, Double)? in w(d).map { (d.day, $0) } }
        }
        return usual(recent: recent(before: reference, band: band, whoop: fromWhoop),
                     longTerm: fromWhoop.map { $0.1 })
    }

    // MARK: daily totals

    /// Whole-day values: totals (calories, steps, strain) and whole-day heart rate (average and peak).
    enum Daily { case calories, steps, strain, avgHR, maxHR }

    /// Your usual FULL day: average of the last 30 completed days before `reference`'s morning (band days, filled
    /// with WHOOP days for strain and calories; steps only from band days). Today's in-progress cycle never counts,
    /// because it is keyed to today's morning, which is excluded.
    static func daily(_ m: Daily, before reference: Date = Date(),
                      nights: [Night] = Engine.shared.nights, whoop: [WhoopDay] = Engine.shared.whoopDays) -> Usual? {
        let band = nights.compactMap { n -> (String, Double)? in
            let v: Double?
            switch m {
            case .calories: v = n.calories
            case .steps: v = n.steps.map(Double.init)
            case .strain: v = n.dayStrain
            case .avgHR: v = n.avgHR
            case .maxHR: v = n.maxHR
            }
            return v.map { (key(n.date), $0) }
        }
        let fromWhoop: [(String, Double)] = whoop.compactMap { d -> (String, Double)? in
            switch m {
            case .calories: return d.calories.map { (d.day, $0) }
            case .strain: return d.strain.map { (d.day, $0) }
            case .avgHR: return d.avgHR.map { (d.day, $0) }
            case .maxHR: return d.maxHR.map { (d.day, $0) }
            case .steps: return nil
            }
        }
        return usual(recent: recent(before: reference, band: band, whoop: fromWhoop),
                     longTerm: fromWhoop.map { $0.1 })
    }

    // MARK: helpers

    private static let dayFormat: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX"); return f
    }()

    /// yyyy-MM-dd of a morning (the same key the WHOOP import and the Trends screen use).
    static func key(_ d: Date) -> String { dayFormat.string(from: d) }

    /// One value per day in the 30 days before `reference`'s day: band first, WHOOP where there is no band value.
    private static func recent(before reference: Date, band: [(String, Double)], whoop: [(String, Double)]) -> [Double] {
        let cal = Calendar.current
        let end = cal.startOfDay(for: reference)
        guard let start = cal.date(byAdding: .day, value: -windowDays, to: end) else { return [] }
        let lo = key(start), hi = key(end)
        var byDay: [String: Double] = [:]
        for (d, v) in whoop where d >= lo && d < hi { byDay[d] = v }
        for (d, v) in band where d >= lo && d < hi { byDay[d] = v }      // band wins on days that have both
        return Array(byDay.values)
    }

    private static func usual(recent: [Double], longTerm: [Double]) -> Usual? {
        if recent.count >= minRecent { return Usual(value: mean(recent), count: recent.count, longTerm: false) }
        if !longTerm.isEmpty { return Usual(value: mean(longTerm), count: longTerm.count, longTerm: true) }
        if !recent.isEmpty { return Usual(value: mean(recent), count: recent.count, longTerm: false) }
        return nil
    }

    static func mean(_ v: [Double]) -> Double { v.isEmpty ? 0 : v.reduce(0, +) / Double(v.count) }

    // MARK: daytime (live) baseline

    /// Your usual awake day: the average of each day's mean over the last 14 days of raw band data, using only
    /// minutes where the band says you're awake (WAKE / STILL / UP), outside any sleep, and not exercising
    /// (heart rate below zone 2). Recomputed at most once a day in the background and cached in UserDefaults.
    struct Daytime: Codable, Equatable {
        var hr: Double?
        var hrv: Double?            // rolling 5-minute RMSSD, ms
        var resp: Double?           // breaths/min
        var skin: Double?           // °C
        var motion: Double?         // g
        var stress: Double?         // 0-100
        var days: Int               // days with at least an hour of awake data
        var computed: Date
    }

    static let daytimeDays = 14
    static let minDaytimeDays = 2
    private static let defaultsKey = "daytimeBaseline.v1"
    private static let lock = NSLock()
    private static var cached: Daytime?
    private static var loaded = false
    private static var running = false
    private static let work = DispatchQueue(label: "bandlab.baselines", qos: .background)

    /// The cached daytime baseline (any thread).
    static var daytime: Daytime? {
        lock.lock(); defer { lock.unlock() }
        if !loaded {
            loaded = true
            if let d = UserDefaults.standard.data(forKey: defaultsKey) {
                cached = try? JSONDecoder().decode(Daytime.self, from: d)
            }
        }
        return cached
    }

    /// The daytime baseline once it has enough days to compare with; nil while still learning.
    static var daytimeReady: Daytime? {
        guard let d = daytime, d.days >= minDaytimeDays else { return nil }
        return d
    }

    /// "learning your usual — 2 more days".
    static func learningText(_ d: Daytime? = daytime) -> String {
        let left = max(1, minDaytimeDays - (d?.days ?? 0))
        return "learning your usual — \(left) more day\(left == 1 ? "" : "s")"
    }

    /// Recomputes the daytime baseline in the background when it wasn't computed today (any thread).
    static func refreshDaytimeIfNeeded(force: Bool = false) {
        let current = daytime
        lock.lock()
        let due = force || current.map { !Calendar.current.isDateInToday($0.computed) } ?? true
        guard due, !running else { lock.unlock(); return }
        running = true
        lock.unlock()
        // Take the nights on the main thread (they are @Published), then do the heavy work on a background queue.
        DispatchQueue.main.async {
            let sleeps = Engine.shared.nights + Engine.shared.naps
            let mains = Engine.shared.nights
            work.async {
                let result = computeDaytime(sleeps: sleeps, nights: mains)
                lock.lock()
                cached = result
                loaded = true
                running = false
                lock.unlock()
                if let data = try? JSONEncoder().encode(result) { UserDefaults.standard.set(data, forKey: defaultsKey) }
                DispatchQueue.main.async { NotificationCenter.default.post(name: .baselinesUpdated, object: nil) }
            }
        }
    }

    /// One awake, non-exercise minute (kept compact so 14 days fit in memory easily).
    private struct AwakeMinute {
        let minute: Int
        let hr: Double
        let motionMax: Double
        let rr: [Int]
    }

    /// Running sums for one minute of raw seconds.
    private struct MinuteAcc {
        var hrSum = 0.0, hrN = 0, skinSum = 0.0, skinN = 0, accSum = 0.0, accN = 0, accMax = 0.0
        var rr: [Int] = []
        var sleeping = false
    }

    private static func computeDaytime(sleeps: [Night], nights: [Night]) -> Daytime {
        let cal = Calendar.current
        let now = Int(Date().timeIntervalSince1970)
        let zones = HeartZones.range(nights)
        var dayHR: [Double] = [], dayHRV: [Double] = [], dayResp: [Double] = [], daySkin: [Double] = [],
            dayMotion: [Double] = []
        var perDay: [[AwakeMinute]] = []
        var goodDays = 0

        for back in (0..<daytimeDays).reversed() {
            guard let dayStart = cal.date(byAdding: .day, value: -back, to: cal.startOfDay(for: Date())) else { continue }
            let from = Int(dayStart.timeIntervalSince1970), to = min(now, from + 86_400)
            guard to > from else { continue }
            let rows = Engine.load(from: from, to: to)
            if rows.isEmpty { continue }
            // Sleep periods overlapping this day (main sleeps and naps).
            let asleep = sleeps.filter { $0.wake >= from && $0.onset <= to }.map { ($0.onset, $0.wake) }

            // Group seconds into minutes; a minute with any sleep second is dropped entirely.
            var mins: [Int: MinuteAcc] = [:]
            for (h, r) in rows {
                let t = Int(h.unix), m = t / 60
                var a = mins[m] ?? MinuteAcc()
                if r.bandState == "SLEEP" || asleep.contains(where: { $0.0 <= t && t <= $0.1 }) {
                    a.sleeping = true
                } else {
                    let hr = Int(r.heartRate)
                    if (25...230).contains(hr) { a.hrSum += Double(hr); a.hrN += 1 }
                    if let s = r.skinTempC { a.skinSum += s; a.skinN += 1 }
                    let g = Double(r.dynamicAccelG)
                    if g.isFinite && g >= 0 && g < 16 { a.accSum += g; a.accN += 1; a.accMax = max(a.accMax, g) }
                    a.rr.append(contentsOf: r.rrMs)
                }
                mins[m] = a
            }

            // Keep awake minutes below zone 2 (zone 2 starts at 60 % of heart-rate reserve).
            var awake: [Int: AwakeMinute] = [:]
            var skins: [Double] = [], motions: [Double] = [], hrs: [Double] = []
            for (m, a) in mins where !a.sleeping && a.hrN > 0 {
                let hr = a.hrSum / Double(a.hrN)
                let reserve = (hr - zones.rest) / max(20, zones.max - zones.rest) * 100
                guard reserve < HeartZones.cutoffs[1] else { continue }
                awake[m] = AwakeMinute(minute: m, hr: hr, motionMax: a.accMax, rr: a.rr)
                hrs.append(hr)
                if a.skinN > 0 { skins.append(a.skinSum / Double(a.skinN)) }
                if a.accN > 0 { motions.append(a.accSum / Double(a.accN)) }
            }
            guard hrs.count >= 60 else { continue }       // under an hour of awake data: not a usable day
            goodDays += 1
            dayHR.append(mean(hrs))
            if skins.count >= 30 { daySkin.append(mean(skins)) }
            if motions.count >= 30 { dayMotion.append(mean(motions)) }

            // HRV: rolling 5-minute RMSSD over awake minutes only (the same method as the Live screen).
            let keys = awake.keys.sorted()
            var hrvs: [Double] = []
            for m in keys {
                let rr = (m - 4...m).flatMap { awake[$0]?.rr ?? [] }
                if let v = Whoop5Experimental.rmssdMs(rr) { hrvs.append(v) }
            }
            if hrvs.count >= 30 { dayHRV.append(mean(hrvs)) }

            // Breathing: run the estimator over each unbroken stretch of awake minutes.
            var resps: [Double] = []
            var run: [Int] = []
            func flush() {
                if run.count >= 2 {
                    let rr = run.flatMap { awake[$0]?.rr ?? [] }
                    for w in Whoop5Experimental.respiratoryRate(rr) {
                        if let b = w.breathsPerMin, (w.peakFraction ?? 0) > 0.1 { resps.append(b) }
                    }
                }
                run.removeAll()
            }
            for m in keys {
                if let last = run.last, m != last + 1 { flush() }
                run.append(m)
            }
            flush()
            if resps.count >= 10 { dayResp.append(mean(resps)) }

            perDay.append(keys.compactMap { awake[$0] })
        }

        var result = Daytime(hr: dayHR.isEmpty ? nil : mean(dayHR), hrv: dayHRV.isEmpty ? nil : mean(dayHRV),
                             resp: dayResp.isEmpty ? nil : mean(dayResp), skin: daySkin.isEmpty ? nil : mean(daySkin),
                             motion: dayMotion.isEmpty ? nil : mean(dayMotion), stress: nil,
                             days: goodDays, computed: Date())

        // Usual daytime stress, scored against the daytime baseline just computed.
        if let hr = result.hr, let hrv = result.hrv {
            let base = Stress.Base(usualHRV: hrv, usualHR: hr, restingHR: zones.rest, hrMax: zones.max, daytime: true)
            var dayStress: [Double] = []
            for minutes in perDay {
                var byMinute: [Int: AwakeMinute] = [:]
                for a in minutes { byMinute[a.minute] = a }
                let scores = minutes.compactMap { a -> Double? in
                    let rr = (a.minute - 4...a.minute).flatMap { byMinute[$0]?.rr ?? [] }
                    return Stress.score(hr: a.hr, motion: a.motionMax, rr5: rr, base: base).value
                }
                if scores.count >= 30 { dayStress.append(mean(scores)) }
            }
            result.stress = dayStress.isEmpty ? nil : mean(dayStress)
        }
        return result
    }
}

// MARK: - shared views

/// A daily total that is still building (today): progress toward your usual full day instead of a red/green verdict.
/// Neutral until the day ends; green once you're already above your usual day.
struct UsualDayProgress: View {
    let icon: String
    let name: String
    let value: Double?
    let usual: Baselines.Usual?
    let unit: String
    var decimals = 0

    private func f(_ v: Double) -> String {
        decimals == 0 ? v.formatted(.number.precision(.fractionLength(0)))
                      : String(format: "%.\(decimals)f", v)
    }

    /// Share of your usual day done so far, 0-1.
    private var fraction: Double {
        guard let v = value, let u = usual?.value, u > 0 else { return 0 }
        return min(1, v / u)
    }

    /// Already above your usual full day.
    private var above: Bool {
        guard let v = value, let u = usual?.value else { return false }
        return v >= u
    }

    private var valueText: String {
        guard let v = value else { return "–" }
        return unit.isEmpty ? f(v) : f(v) + " " + unit
    }

    private func progressText(_ u: Baselines.Usual) -> String {
        let done: String = value.map { f($0) } ?? "0"
        let usualText: String = unit.isEmpty ? f(u.value) : f(u.value) + " " + unit
        let source: String = u.longTerm ? " (WHOOP average)" : " (last 30 days)"
        return done + " of your usual " + usualText + source
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.title3).foregroundStyle(.secondary).frame(width: 28)
                Text(name.uppercased()).font(.footnote.weight(.bold)).tracking(0.8).foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer()
                Text(valueText)
                    .font(.title3.weight(.bold)).monospacedDigit()
                    .foregroundStyle(above ? Theme.green : Color.primary)
            }
            if let u = usual {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.line)
                        Capsule().fill(above ? Theme.green : Theme.accent)
                            .frame(width: max(6, g.size.width * CGFloat(fraction)))
                    }
                }
                .frame(height: 6)
                Text(progressText(u))
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            } else {
                Text("No usual day to compare with yet").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
    }
}
