import Foundation
import SwiftUI
import Whoop5Protocol

/// Stress, 0–100, minute by minute — how hard your nervous system is working while you're NOT exercising.
///
/// Like WHOOP's Stress Monitor it compares your heart rate and HRV with your own resting baselines:
///  - HRV part (60 %): how far your rolling 5-minute HRV sits below your overnight HRV baseline;
///  - heart-rate part (40 %): how far your heart rate sits above your resting heart rate, relative to your range.
/// Minutes where you're moving hard or your heart rate is in zone 2+ count as activity, not stress.
enum Stress {
    struct Minute { let date: Date; let value: Double?; let active: Bool }

    static func color(_ v: Double?) -> Color {
        guard let v else { return .gray }
        return v < 34 ? Theme.green : v < 67 ? Theme.yellow : Theme.red
    }

    static func label(_ v: Double?) -> String {
        guard let v else { return "–" }
        return v < 34 ? "Calm" : v < 67 ? "Moderate" : "High"
    }

    static let explanation = """
    Stress compares your heart rate and heart rate variability right now with your own overnight baselines. \
    A calm, rested body shows a low heart rate and high HRV; mental stress, anxiety, caffeine, illness, dehydration \
    or poor sleep push heart rate up and HRV down. 0–33 calm · 34–66 moderate · 67–100 high. \
    Exercise is shown as activity, not stress.
    """

    /// Baselines from recent nights: overnight HRV and resting heart rate.
    static func baselines(_ nights: [Night]) -> (hrv: Double, rhr: Double, hrMax: Double) {
        let recent = nights.suffix(14)
        let hrvs = recent.compactMap(\.hrv), rhrs = recent.compactMap(\.rhr)
        let hrv = hrvs.isEmpty ? 70 : hrvs.reduce(0, +) / Double(hrvs.count)
        let rhr = rhrs.isEmpty ? 55 : rhrs.reduce(0, +) / Double(rhrs.count)
        return (hrv, rhr, Fitness.maxHR(nights))
    }

    /// One value per minute from band records (needs beat-to-beat data; minutes without it are nil).
    static func minutes(_ rows: ArraySlice<(RecordHeader, R18)>, nights: [Night]) -> [Minute] {
        let b = baselines(nights)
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
            let reserve = (hr - b.rhr) / max(20, b.hrMax - b.rhr)
            if reserve >= 0.6 || motion > 0.35 { return Minute(date: date, value: nil, active: true) }
            let rr = (m - 4...m).flatMap { byMinute[$0]?.flatMap { $0.1.rrMs } ?? [] }
            guard let rmssd = Whoop5Experimental.rmssdMs(rr) else { return Minute(date: date, value: nil, active: false) }
            let hrvPart = max(0, min(1, 1 - rmssd / b.hrv))
            let hrPart = max(0, min(1, reserve / 0.4))
            return Minute(date: date, value: 100 * (0.6 * hrvPart + 0.4 * hrPart), active: false)
        }
    }
}
