import SwiftUI

/// Heart-rate zones as a share of your heart-rate reserve (resting → maximum), the same cut-offs the Strain screen
/// uses: zone 1 from 40 %, zone 2 from 60 %, 3 from 70 %, 4 from 80 %, 5 from 90 %. Zone 0 = below 40 % (at rest).
/// Resting heart rate is last night's (55 if there is no night yet); maximum is `Fitness.maxHR`.
enum HeartZones {
    static let cutoffs: [Double] = [40, 60, 70, 80, 90]
    static let colors: [Color] = [.gray, .blue, .teal, Theme.green, Theme.yellow, Theme.red]

    /// Resting and maximum heart rate the zones are built on.
    static func range(_ nights: [Night] = Engine.shared.nights) -> (rest: Double, max: Double) {
        let rest = nights.last?.rhr ?? 55
        return (rest, max(rest + 20, Fitness.maxHR(nights)))
    }

    /// Percent of heart-rate reserve (0 % = resting, 100 % = maximum).
    static func reservePercent(_ hr: Double, nights: [Night] = Engine.shared.nights) -> Double {
        let r = range(nights)
        return (hr - r.rest) / (r.max - r.rest) * 100
    }

    /// Zone 0–5 for a heart rate (0 when there is no reading).
    static func zone(_ hr: Double?, nights: [Night] = Engine.shared.nights) -> Int {
        guard let hr else { return 0 }
        let pct = reservePercent(hr, nights: nights)
        return cutoffs.filter { pct >= $0 }.count
    }

    static func color(_ zone: Int) -> Color { colors[max(0, min(5, zone))] }

    /// Heart-rate color for a reading: gray when there is none.
    static func color(hr: Double?, nights: [Night] = Engine.shared.nights) -> Color {
        hr == nil ? .gray : color(zone(hr, nights: nights))
    }

    /// The bpm range of zone 1–5 (upper bound = the next zone's start − 1; zone 5 runs up to your maximum).
    static func bpmRange(_ zone: Int, nights: [Night] = Engine.shared.nights) -> ClosedRange<Int> {
        let r = range(nights)
        let z = max(1, min(5, zone))
        let bpm = { (pct: Double) in Int((r.rest + pct / 100 * (r.max - r.rest)).rounded()) }
        let low = bpm(cutoffs[z - 1])
        let high = z < 5 ? bpm(cutoffs[z]) - 1 : Int(r.max.rounded())
        return low...max(low, high)
    }
}
