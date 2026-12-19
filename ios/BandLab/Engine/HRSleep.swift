import Foundation
import Whoop5Protocol

/// Backup nights, for when the band kept no data of its own (battery ran flat, clock lost, WHOOP data lock): sleep is
/// found from the live heart rate the phone saved. Checked in the PC lab against nights the band scored itself: it
/// found every night and no extra ones, usually within about an hour of the band's sleep time. It can't see movement,
/// so lying awake or sitting very still right next to a sleep counts as sleep. No stages, skin temperature or oxygen.
enum HRSleep {
    struct Minute { var hr: Double; var rr: [Int] }
    struct Period { var start: Int; var end: Int; var asleepMin: Int }      // unix minutes

    /// Saved live seconds as minutes (unix minute -> mean heart rate and beat intervals).
    static func liveMinutes(from: Int, to: Int) -> [Int: Minute] {
        var sums: [Int: (total: Int, count: Int, rr: [Int])] = [:]
        for s in Store.shared.liveHR(from: from, to: to) where (25...230).contains(s.hr) {
            var v = sums[s.unix / 60] ?? (0, 0, [])
            v.total += s.hr
            v.count += 1
            v.rr += s.rr
            sums[s.unix / 60] = v
        }
        var out: [Int: Minute] = [:]
        for (m, v) in sums where v.count >= 20 {
            out[m] = Minute(hr: Double(v.total) / Double(v.count), rr: v.rr)
        }
        return out
    }

    /// Asleep = heart rate (21-minute median) near the lowest of the surrounding 24 hours, for 3 h or more.
    static func periods(_ minutes: [Int: Double]) -> [Period] {
        guard let first = minutes.keys.min(), let last = minutes.keys.max(), last - first < 100 * 1440 else { return [] }
        let n = last - first + 1
        var med = [Double?](repeating: nil, count: n)
        for i in 0..<n {
            var near: [Double] = []
            for k in (i - 10)...(i + 10) {
                if let v = minutes[first + k] { near.append(v) }
            }
            if near.count >= 10 { med[i] = SleepStages.median(near) }
        }
        var low = [Bool](repeating: false, count: n)
        for b in stride(from: 0, to: n, by: 10) {
            let around: [Double] = med[max(0, b - 720)..<min(n, b + 720)].compactMap { $0 }
            guard around.count >= 240, let lo = SleepStages.percentile(around, 5),
                  let hi = SleepStages.percentile(around, 80) else { continue }
            let margin: Double = min(18, max(10, 0.3 * (hi - lo)))
            for i in b..<min(n, b + 10) {
                if let v = med[i] { low[i] = v < lo + margin }
            }
        }
        var out: [Period] = []
        var start: Int? = nil
        for i in 0...n {
            let on = i < n && low[i]
            if on {
                if start == nil { start = i }
            } else if let s = start {
                start = nil
                let length = i - s
                if length < 20 { continue }
                if let p = out.last, first + s - p.end < 45 {
                    out[out.count - 1].end = first + i
                    out[out.count - 1].asleepMin += length
                } else {
                    out.append(Period(start: first + s, end: first + i, asleepMin: length))
                }
            }
        }
        return out.filter { $0.asleepMin >= 180 }
    }

    /// Adds backup nights to the band's own nights. `stored` are the nights already saved on the phone.
    static func addNights(to band: [Night], records: [(RecordHeader, R18)], live: [Int: Minute],
                          stored: [Night], now: Int) -> [Night] {
        guard let lastLive = live.keys.max() else { return band }
        let bandMinutes = Engine.perMinuteHR(records[...])
        let all: [Int: Double] = live.mapValues { $0.hr }.merging(bandMinutes) { _, b in b }
        let found = periods(all)
        var out = band
        var added: [Night] = []
        for (i, p) in found.enumerated() {
            // Wait until you are clearly up (30 min of awake data, or 45 min without any).
            guard lastLive - p.end >= 30 || now / 60 - p.end >= 45 else { continue }
            let span = p.end - p.start
            let covered = (p.start..<p.end).filter { bandMinutes[$0] != nil }.count
            if Double(covered) >= 0.8 * Double(span) { continue }          // the band recorded it: its own answer counts
            let a = p.start * 60, b = p.end * 60
            func clashes(_ n: Night) -> Bool { n.onset < b && a < n.wake }
            let bandSleep = out.filter(clashes).reduce(0.0) { $0 + $1.asleepMin }
            if bandSleep >= 0.6 * Double(p.asleepMin) { continue }
            if stored.contains(where: { $0.source == "band" && clashes($0) && $0.asleepMin >= 0.6 * Double(p.asleepMin) }) { continue }
            out.removeAll(where: clashes)
            let next = found.dropFirst(i + 1).first?.start ?? now / 60
            added.append(night(p, until: min(next, p.start + 36 * 60), all: all, live: live, records: records))
        }
        return (out + added).sorted { $0.onset < $1.onset }
    }

    private static func night(_ p: Period, until next: Int, all: [Int: Double], live: [Int: Minute],
                              records: [(RecordHeader, R18)]) -> Night {
        var rmssds: [Double] = [], lows: [Double] = [], beats: [Int] = []
        for m in stride(from: p.start, to: p.end, by: 5) {
            let five = m..<min(m + 5, p.end)
            let rr: [Int] = five.flatMap { live[$0]?.rr ?? [] }
            if let v = Whoop5Experimental.rmssdMs(rr) { rmssds.append(v) }
            beats += rr
            let hrs: [Double] = five.compactMap { all[$0] }
            if hrs.count >= 3 { lows.append(hrs.reduce(0, +) / Double(hrs.count)) }
        }
        let resp = Whoop5Experimental.respiratoryRate(beats).compactMap(\.breathsPerMin)
        var day: [Double] = []
        for m in p.start..<max(next, p.end) {
            if let v = all[m] { day.append(v) }
        }
        let rhr = lows.min().map { $0 + Engine.rhrOffset }
        let load = day.filter { $0 >= 94 }.reduce(0.0) { $0 + exp(0.065 * ($1 - 100)) }
        let strain = min(21, 0.78115 * pow(load, 0.40855))
        let avg = day.isEmpty ? nil : day.reduce(0, +) / Double(day.count)
        let rest = rhr ?? 55, hrMax = Profile.current.effectiveMaxHR
        let active = day.filter { ($0 - rest) / (hrMax - rest) >= 0.6 }.count
        return Night(
            onset: p.start * 60, wake: p.end * 60, inBedMin: Double(p.end - p.start), asleepMin: Double(p.asleepMin) * 0.95,
            hrv: Engine.median(rmssds), rhr: rhr, respRate: Engine.median(resp), skinTempC: nil,
            skinTempDev: nil, spo2: nil, sleepNeedMin: 0, sleepPerformance: 0, recovery: nil,
            dayStrain: strain, calories: Engine.calories(hours: Double(next - p.start) / 60, avgHR: avg, strain: strain),
            source: "hr", avgHR: avg, maxHR: day.max(), activeMin: Double(active), isNap: false)
    }
}
