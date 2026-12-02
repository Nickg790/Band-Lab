import Foundation
import Whoop5Protocol

/// Body-clock (chronotype) ESTIMATE from overnight raw data.
///
/// Each night we look for two markers of the circadian low point:
///  - the time of the lowest 30-minute smoothed heart rate, and
///  - the time of the highest 30-minute smoothed wrist skin temperature (the wrist warms up while core
///    temperature bottoms out).
/// The average over the last 7–14 nights is "your body-clock low point". Waking well after it (2 h+) usually feels
/// easier than waking close to or before it. This is a rough guide, not a lab measurement (that needs core
/// temperature or melatonin).
///
/// Times are kept as "minutes since the previous noon" (local time): 720 = midnight, 960 = 4:00 AM. That keeps
/// a whole night on one line without wrapping at midnight.
enum ClockMath {
    static func sinceNoon(_ unix: Int) -> Double {
        let c = Calendar.current.dateComponents([.hour, .minute, .second], from: Date(timeIntervalSince1970: TimeInterval(unix)))
        let m = Double((c.hour ?? 0) * 60 + (c.minute ?? 0)) + Double(c.second ?? 0) / 60 - 720
        return m < 0 ? m + 1440 : m
    }

    static func sinceNoon(hour: Int, minute: Int) -> Double {
        let m = Double(hour * 60 + minute) - 720
        return m < 0 ? m + 1440 : m
    }

    /// "4:10 AM" (follows the phone's 12/24 h setting).
    static func clock(_ sinceNoon: Double) -> String {
        let total = ((Int(sinceNoon.rounded()) + 720) % 1440 + 1440) % 1440
        let d = Calendar.current.date(bySettingHour: total / 60, minute: total % 60, second: 0, of: Date()) ?? Date()
        return d.formatted(date: .omitted, time: .shortened)
    }

    /// "7h 12m"
    static func hm(_ minutes: Double) -> String {
        let m = Int(abs(minutes).rounded())
        return "\(m / 60)h \(String(format: "%02d", m % 60))m"
    }

    static func mean(_ v: [Double]) -> Double? { v.isEmpty ? nil : v.reduce(0, +) / Double(v.count) }

    static func sd(_ v: [Double]) -> Double? {
        guard v.count >= 2, let m = mean(v) else { return nil }
        return (v.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(v.count - 1)).squareRoot()
    }
}

/// The two markers found in one night (minutes since noon), nil when that night had too little data.
struct NightClock: Codable, Equatable {
    var hrLow: Double?
    var tempPeak: Double?
    /// The night's low-point estimate: the average of both markers when both exist.
    var lowPoint: Double? {
        switch (hrLow, tempPeak) {
        case let (h?, t?): return (h + t) / 2
        case let (h?, nil): return h
        case let (nil, t?): return t
        default: return nil
        }
    }
}

enum Chronotype: String {
    case early = "Early type", intermediate = "Intermediate type", late = "Late type"

    /// Rough cut-offs on the low point: typical adults bottom out around 4–5 AM.
    static func from(lowPoint: Double) -> Chronotype {
        if lowPoint < ClockMath.sinceNoon(hour: 3, minute: 45) { return .early }
        if lowPoint > ClockMath.sinceNoon(hour: 5, minute: 15) { return .late }
        return .intermediate
    }

    var blurb: String {
        switch self {
        case .early: return "Your body clock runs early: you likely feel best in the morning and get sleepy early in the evening."
        case .intermediate: return "Your body clock is in the middle of the range: neither a strong morning nor evening person."
        case .late: return "Your body clock runs late: mornings are harder and you likely feel most alert later in the day."
        }
    }
}

struct BodyClockResult: Equatable {
    static let minNights = 5

    var nightsUsed: Int                 // nights with a usable low point (of the last 14)
    var lowPoint: Double?               // average, minutes since noon
    var hrLow: Double?
    var tempPeak: Double?
    var midpoint: Double?               // average sleep midpoint, last 14 nights
    var wake: Double?                   // the alarm time when it is on, else your average weekday wake
    var wakeIsAlarm: Bool
    var sleepNeedMin: Double
    var weekdayMid: Double?
    var weekendMid: Double?

    var enough: Bool { nightsUsed >= Self.minNights && lowPoint != nil }
    var chronotype: Chronotype? { enough ? lowPoint.map(Chronotype.from) : nil }

    /// Weekend minus weekday sleep midpoint, minutes (positive = later on weekends).
    var socialJetLag: Double? {
        guard let a = weekendMid, let b = weekdayMid else { return nil }
        return a - b
    }

    /// Minutes between the low point and wake time.
    var wakeGap: Double? {
        guard let l = lowPoint, let w = wake else { return nil }
        return w - l
    }

    /// Suggested wake window: 2–3 h after the low point. Bedtime = that minus your sleep need and ~15 min to fall asleep.
    var wakeWindow: ClosedRange<Double>? { lowPoint.map { ($0 + 120)...($0 + 180) } }
    var bedWindow: ClosedRange<Double>? {
        wakeWindow.map { ($0.lowerBound - sleepNeedMin - 15)...($0.upperBound - sleepNeedMin - 15) }
    }
}

final class BodyClock: ObservableObject {
    static let shared = BodyClock()

    @Published private(set) var result: BodyClockResult?
    @Published private(set) var busy = false

    private let work = DispatchQueue(label: "bandlab.bodyclock", qos: .utility)
    private static let cacheKey = "bodyClockNights"

    /// Recomputes in the background. Each night's markers are cached (raw data is pruned after ~2 weeks and decoding
    /// a night is slow), keyed by onset and wake so a rescored night is redone.
    func refresh(nights: [Night]) {
        let mains = nights.filter { $0.isNap != true }
        let recent = Array(mains.suffix(14))
        let socialNights = Array(mains.suffix(28))
        DispatchQueue.main.async { self.busy = true }
        work.async {
            var cache = (UserDefaults.standard.data(forKey: Self.cacheKey))
                .flatMap { try? JSONDecoder().decode([String: NightClock].self, from: $0) } ?? [:]
            var used: [NightClock] = []
            for n in recent {
                let key = "\(n.onset)-\(n.wake)"
                let c = cache[key] ?? Self.analyse(n)
                cache[key] = c
                if c.lowPoint != nil { used.append(c) }
            }
            // keep the cache small: only nights still in the window
            let keep = Set(mains.suffix(40).map { "\($0.onset)-\($0.wake)" })
            cache = cache.filter { keep.contains($0.key) }
            if let d = try? JSONEncoder().encode(cache) { UserDefaults.standard.set(d, forKey: Self.cacheKey) }

            let r = Self.summarise(used: used, recent: recent, social: socialNights)
            DispatchQueue.main.async {
                self.result = r
                self.busy = false
            }
        }
    }

    private static func summarise(used: [NightClock], recent: [Night], social: [Night]) -> BodyClockResult {
        let cal = Calendar.current
        let mids = recent.map { ClockMath.sinceNoon(($0.onset + $0.wake) / 2) }
        // weekend nights = the ones ending on Saturday or Sunday morning
        func isWeekend(_ n: Night) -> Bool { [1, 7].contains(cal.component(.weekday, from: n.date)) }
        let weekdayMids = social.filter { !isWeekend($0) }.map { ClockMath.sinceNoon(($0.onset + $0.wake) / 2) }
        let weekendMids = social.filter(isWeekend).map { ClockMath.sinceNoon(($0.onset + $0.wake) / 2) }

        let alarm = AlarmConfig.current
        var wake: Double?
        if alarm.enabled {
            wake = ClockMath.sinceNoon(hour: alarm.hour, minute: alarm.minute)
        } else {
            let w = recent.filter { !isWeekend($0) }.map { ClockMath.sinceNoon($0.wake) }
            wake = ClockMath.mean(w.isEmpty ? recent.map { ClockMath.sinceNoon($0.wake) } : w)
        }
        let needs = recent.suffix(7).map(\.sleepNeedMin).filter { $0 > 0 }

        return BodyClockResult(
            nightsUsed: used.count,
            lowPoint: ClockMath.mean(used.compactMap(\.lowPoint)),
            hrLow: ClockMath.mean(used.compactMap(\.hrLow)),
            tempPeak: ClockMath.mean(used.compactMap(\.tempPeak)),
            midpoint: ClockMath.mean(mids),
            wake: wake,
            wakeIsAlarm: alarm.enabled,
            sleepNeedMin: ClockMath.mean(needs) ?? 465,
            weekdayMid: weekdayMids.count >= 2 ? ClockMath.mean(weekdayMids) : nil,
            weekendMid: weekendMids.count >= 2 ? ClockMath.mean(weekendMids) : nil)
    }

    /// Finds the smoothed heart-rate minimum and skin-temperature peak in one night's raw seconds.
    static func analyse(_ n: Night) -> NightClock {
        guard n.wake - n.onset >= 3 * 3600 else { return NightClock() }
        let rows = Engine.load(from: n.onset, to: n.wake)
        guard rows.count > 3600 else { return NightClock() }
        let hr = Engine.perMinuteHR(rows[...])
        var tSums: [Int: (Double, Int)] = [:]
        for (h, r) in rows {
            guard let t = r.skinTempC, (25...40).contains(t) else { continue }
            let m = Int(h.unix) / 60, s = tSums[m] ?? (0, 0)
            tSums[m] = (s.0 + t, s.1 + 1)
        }
        let temp = tSums.mapValues { $0.0 / Double($0.1) }
        // skip the first 45 min (falling asleep, HR still settling) and the last 15 min (waking up)
        let lo = n.onset / 60 + 45, hi = n.wake / 60 - 15
        let hrLow = extreme(smoothed(hr), lo: lo, hi: hi, lowest: true)
        let tPeak = extreme(smoothed(temp), lo: lo, hi: hi, lowest: false)
        return NightClock(hrLow: hrLow.map { ClockMath.sinceNoon($0 * 60) },
                          tempPeak: tPeak.map { ClockMath.sinceNoon($0 * 60) })
    }

    /// 30-minute centred rolling mean over per-minute values (needs ≥ 15 minutes of data in each window).
    private static func smoothed(_ perMinute: [Int: Double]) -> [(minute: Int, value: Double)] {
        let pts = perMinute.sorted { $0.key < $1.key }
        var out: [(minute: Int, value: Double)] = []
        var a = 0, b = 0, sum = 0.0
        for p in pts {
            while b < pts.count, pts[b].key <= p.key + 15 { sum += pts[b].value; b += 1 }
            while a < b, pts[a].key < p.key - 15 { sum -= pts[a].value; a += 1 }
            let n = b - a
            if n >= 15 { out.append((p.key, sum / Double(n))) }
        }
        return out
    }

    private static func extreme(_ s: [(minute: Int, value: Double)], lo: Int, hi: Int, lowest: Bool) -> Int? {
        let inside = s.filter { $0.minute >= lo && $0.minute <= hi }
        let best = lowest ? inside.min { $0.value < $1.value } : inside.max { $0.value < $1.value }
        return best?.minute
    }
}
