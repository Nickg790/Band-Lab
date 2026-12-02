import Foundation
import SwiftUI
import Whoop5Protocol

/// Stress, 0–100, minute by minute — how hard your nervous system is working while you're NOT exercising.
///
/// It compares your heart rate and HRV with your usual DAYTIME values (Baselines.Daytime: your awake, non-exercise
/// daily average over the last 14 days), so an ordinary calm day reads low:
///  - HRV part (60 %): how far your rolling 5-minute HRV sits below your usual daytime HRV;
///  - heart-rate part (40 %): how far your heart rate sits above your usual daytime heart rate, relative to your
///    heart-rate range (full score at +30 % of heart-rate reserve).
/// Until there are 2 days of awake data it falls back to your overnight HRV and resting heart rate.
/// Minutes where you're moving hard or your heart rate is in zone 2+ count as activity, not stress.
enum Stress {
    struct Minute { let date: Date; let value: Double?; let active: Bool }

    /// What a minute is compared with.
    struct Base {
        var usualHRV: Double        // ms
        var usualHR: Double         // bpm
        var restingHR: Double       // overnight resting HR, for zones / activity detection only
        var hrMax: Double
        var daytime: Bool           // false = still learning, overnight fallback
    }

    static func color(_ v: Double?) -> Color {
        guard let v else { return .gray }
        return v < 34 ? Theme.green : v < 67 ? Theme.yellow : Theme.red
    }

    static func label(_ v: Double?) -> String {
        guard let v else { return "–" }
        return v < 34 ? "Calm" : v < 67 ? "Moderate" : "High"
    }

    static let explanation = """
    Stress compares your heart rate and heart rate variability right now with your own usual daytime values \
    (awake and not exercising, last 14 days), so an ordinary calm day reads low. Mental stress, anxiety, caffeine, \
    illness, dehydration or poor sleep push heart rate up and HRV down. 0–33 calm · 34–66 moderate · 67–100 high. \
    Exercise is shown as activity, not stress. An estimate, not a diagnosis.
    """

    /// One line for the screen: what stress is being compared with right now.
    static func baselineLine(_ nights: [Night] = Engine.shared.nights) -> String {
        let b = base(nights)
        if b.daytime {
            return String(format: "Compared with your usual daytime heart rate (%.0f bpm) and HRV (%.0f ms).",
                          b.usualHR, b.usualHRV)
        }
        return "Daytime baseline: " + Baselines.learningText() + ". Until then compared with your overnight values."
    }

    /// Daytime averages when there are enough of them, else overnight HRV and resting heart rate (14 nights).
    static func base(_ nights: [Night]) -> Base {
        let hrMax = Fitness.maxHR(nights)
        let recent = nights.suffix(14)
        let rhrs = recent.compactMap(\.rhr)
        let rest = rhrs.isEmpty ? 55 : rhrs.reduce(0, +) / Double(rhrs.count)
        if let d = Baselines.daytimeReady, let hr = d.hr, let hrv = d.hrv {
            return Base(usualHRV: hrv, usualHR: hr, restingHR: rest, hrMax: hrMax, daytime: true)
        }
        let hrvs = recent.compactMap(\.hrv)
        let hrv = hrvs.isEmpty ? 70 : hrvs.reduce(0, +) / Double(hrvs.count)
        return Base(usualHRV: hrv, usualHR: rest, restingHR: rest, hrMax: hrMax, daytime: false)
    }

    /// Score one minute: `hr` its mean heart rate, `motion` its peak movement, `rr5` the beat-to-beat intervals of the
    /// last 5 minutes. Active minutes (zone 2+ or clear movement) get no stress value.
    static func score(hr: Double, motion: Double, rr5: [Int], base b: Base) -> (value: Double?, active: Bool) {
        let range = max(20, b.hrMax - b.restingHR)
        let reserve = (hr - b.restingHR) / range
        if reserve >= 0.6 || motion > 0.35 { return (nil, true) }
        guard let rmssd = Whoop5Experimental.rmssdMs(rr5) else { return (nil, false) }
        let hrvPart = max(0, min(1, 1 - rmssd / b.usualHRV))
        // Overnight fallback keeps the original scale (+40 % of reserve = full); daytime uses +30 % above usual.
        let hrPart = b.daytime ? max(0, min(1, (hr - b.usualHR) / range / 0.3))
                               : max(0, min(1, reserve / 0.4))
        return (100 * (0.6 * hrvPart + 0.4 * hrPart), false)
    }

    /// One value per minute from band records (needs beat-to-beat data; minutes without it are nil).
    static func minutes(_ rows: ArraySlice<(RecordHeader, R18)>, nights: [Night]) -> [Minute] {
        Baselines.refreshDaytimeIfNeeded()          // cheap check; recomputes in the background once a day
        let b = base(nights)
        var byMinute: [Int: [(RecordHeader, R18)]] = [:]
        for r in rows { byMinute[Int(r.0.unix) / 60, default: []].append(r) }
        let keys = byMinute.keys.sorted()
        return keys.map { m in
            let rs = byMinute[m]!
            let hrs = rs.map { Double($0.1.heartRate) }.filter { (25...230).contains($0) }
            let date = Date(timeIntervalSince1970: TimeInterval(m * 60))
            guard !hrs.isEmpty else { return Minute(date: date, value: nil, active: false) }
            let hr = hrs.reduce(0, +) / Double(hrs.count)
            let motion = rs.map { Double($0.1.dynamicAccelG) }.filter(\.isFinite).max() ?? 0
            let rr = (m - 4...m).flatMap { byMinute[$0]?.flatMap { $0.1.rrMs } ?? [] }
            let s = score(hr: hr, motion: motion, rr5: rr, base: b)
            return Minute(date: date, value: s.value, active: s.active)
        }
    }
}
