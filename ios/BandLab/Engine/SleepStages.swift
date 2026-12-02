import Foundation
import Whoop5Protocol

/// Sleep stages (awake / light / deep / REM) per 30-second epoch — an ESTIMATE, not a sleep-lab measurement.
///
/// No night exists with both raw band data and WHOOP stage labels, so this is not a trained classifier. It is an
/// interpretable heuristic; only its thresholds were calibrated (lab/sleep_stages.py, Dec 2026) so that, averaged
/// over the available band nights, the stage shares of asleep time match this person's long-term WHOOP averages
/// (553 nights: light 47.6 %, deep 30.9 %, REM 21.5 % of asleep). Per-night shares still move with the signals.
/// Twin of lab/sleep_stages.py — keep the two in step; method notes in lab/SLEEP_STAGES.md.
///
/// Method, per epoch:
///  1. Awake if outside the band's sleep periods, if at least half its seconds are not band state SLEEP, or if the
///     band moved (peak dynamic acceleration >= 0.05 g in this or a neighbouring epoch) while heart rate is >= 12.96
///     bpm above the night's low (5th percentile of epoch heart rates).
///  2. Rolling 5-minute features: RMSSD from beat-to-beat intervals, mean heart rate and its epoch-to-epoch SD.
///     HRV and heart rate are compared with 60-minute local medians (removes the slow overnight drift) and heart
///     rate also with the night's low. Each feature is z-scored with fixed scales from the lab.
///  3. Deep score = HRV up − heart rate up − ½ heart-rate irregularity − ½ heart rate above the night's low
///                  + prior (early in each ~90-min cycle, and early in the night).
///     REM score  = heart-rate irregularity + ½ heart rate up − ½ HRV up + prior (late in each cycle, later in the
///                  night); no REM in the first hour after falling asleep.
///     Deep if deep score >= 1.193, else REM if REM score >= 1.357, else light.
///  4. Smoothing: a 9-epoch majority vote over the sleep stages, then runs shorter than 1 min (awake) or 2 min
///     (sleep stages) are absorbed into the stage before them.
enum SleepStages {
    static let epochS = 30
    static let windowEpochs = 10            // rolling features over 5 minutes (epochs i-4 ... i+5)
    static let baselineEpochs = 120         // 60-minute local baselines
    static let cycleH = 1.5
    static let remLatencyH = 1.0
    static let awakeStateFrac = 0.5
    static let moveG = 0.05
    static let wTime = 0.8

    // Calibrated in lab/sleep_stages.py on 5 band nights (Nov 26 – Dec 2 2026)
    static let thDeep = 1.193
    static let thREM = 1.357
    static let hrWakeBpm = 12.96
    // Feature scales (pooled mean, SD) for z-scores
    static let rmDevScale = (-0.001, 0.13)
    static let hrDevScale = (1.061, 2.617)
    static let hrRelScale = (6.065, 4.507)
    static let hrSDScale = (2.231, 2.263)

    /// Long-term WHOOP averages the thresholds were matched to (shares of asleep time).
    static let whoopLight = 0.476, whoopDeep = 0.309, whoopREM = 0.215

    struct Result {
        var start: Int              // unix s of epoch 0
        var stages: [UInt8]         // per epoch: 0 awake, 1 light, 2 deep, 3 REM
        var inBedEpochs: Int
        var counts: [Int]           // in-bed epochs per stage

        var asleepEpochs: Int { counts[1] + counts[2] + counts[3] }
        var restorativePct: Double? {
            asleepEpochs > 0 ? Double(counts[2] + counts[3]) / Double(asleepEpochs) * 100 : nil
        }
    }

    /// Stages for one night from the band's seconds between band onset and wake; `periods` are the band sleep
    /// periods (onset, offset) making up the night — epochs outside them count as awake (out of bed).
    static func stage(_ rows: ArraySlice<(RecordHeader, R18)>, periods: [(Int, Int)]) -> Result? {
        guard let onset = periods.first?.0, let wake = periods.last?.1, wake > onset else { return nil }
        let n = (wake - onset) / epochS + 1
        var hrSum = [Double](repeating: 0, count: n), hrN = [Double](repeating: 0, count: n)
        var acc = [Double](repeating: 0, count: n), notSleep = [Double](repeating: 0, count: n)
        var secs = [Double](repeating: 0, count: n)
        var rr = [[Int]](repeating: [], count: n)
        for (h, r) in rows {
            let t = Int(h.unix)
            guard t >= onset, t <= wake else { continue }
            let i = (t - onset) / epochS
            secs[i] += 1
            let hr = Int(r.heartRate)
            if (25...230).contains(hr) { hrSum[i] += Double(hr); hrN[i] += 1 }
            let a = Double(r.dynamicAccelG)
            if a.isFinite { acc[i] = max(acc[i], a) }
            if r.bandState != "SLEEP" { notSleep[i] += 1 }
            rr[i].append(contentsOf: r.rrMs)
        }
        let inBed: [Bool] = (0..<n).map { i in
            let mid = onset + i * epochS + epochS / 2
            return periods.contains { $0.0 <= mid && mid <= $0.1 }
        }
        let hr: [Double] = (0..<n).map { hrN[$0] > 0 ? hrSum[$0] / hrN[$0] : .nan }
        let nsFrac: [Double] = (0..<n).map { secs[$0] > 0 ? notSleep[$0] / secs[$0] : 1 }
        let validHR = (0..<n).filter { inBed[$0] && !hr[$0].isNaN }.map { hr[$0] }
        let hrLow = percentile(validHR, 5) ?? 50

        // rolling 5-minute features
        var rm = [Double](repeating: .nan, count: n), hrW = rm, sdW = rm
        for i in 0..<n {
            let lo = max(0, i - windowEpochs / 2 + 1), hi = min(n, i + windowEpochs / 2 + 1)
            if let v = Whoop5Experimental.rmssdMs(rr[lo..<hi].flatMap { $0 }) { rm[i] = v }
            let w = hr[lo..<hi].filter { !$0.isNaN }
            if !w.isEmpty {
                let m = w.reduce(0, +) / Double(w.count)
                hrW[i] = m
                if w.count >= 3 { sdW[i] = (w.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(w.count)).squareRoot() }
            }
        }
        let hrBase = rollingMedian(hr, baselineEpochs), rmBase = rollingMedian(rm, baselineEpochs)

        func z(_ x: Double, _ s: (Double, Double)) -> Double {
            let v = (x - s.0) / s.1
            return v.isFinite ? v : 0
        }
        var raw = [UInt8](repeating: 1, count: n)
        for i in 0..<n {
            let tH = (Double(i * epochS) + Double(epochS) / 2) / 3600
            let phase = tH.truncatingRemainder(dividingBy: cycleH) / cycleH
            let deepPrior = (0.5 + 0.5 * cos(2 * .pi * (phase - 0.30))) * exp(-tH / 3.5)
            let remPrior = (0.5 + 0.5 * cos(2 * .pi * (phase - 0.85))) * (1 - exp(-tH / 2.0))
            let rmz = z(log(rm[i] / rmBase[i]), rmDevScale), devz = z(hrW[i] - hrBase[i], hrDevScale)
            let relz = z(hrW[i] - hrLow, hrRelScale), sdz = z(sdW[i], hrSDScale)
            let deep = rmz - devz - 0.5 * sdz - 0.5 * relz + wTime * 4 * (deepPrior - 0.25)
            let rem = tH < remLatencyH ? -99 : sdz + 0.5 * devz - 0.5 * rmz + wTime * 4 * (remPrior - 0.25)
            raw[i] = deep >= thDeep ? 2 : rem >= thREM ? 3 : 1

            // awake: out of bed, band not in its sleep state, or moving with a heart-rate surge
            let moving = acc[i] >= moveG || (i > 0 && acc[i - 1] >= moveG) || (i + 1 < n && acc[i + 1] >= moveG)
            let surge = !hr[i].isNaN && hr[i] - hrLow >= hrWakeBpm
            if !inBed[i] || nsFrac[i] >= awakeStateFrac || (moving && surge) { raw[i] = 0 }
        }
        let stages = smooth(raw, inBed: inBed)
        var counts = [0, 0, 0, 0]
        for i in 0..<n where inBed[i] { counts[Int(stages[i])] += 1 }
        return Result(start: onset, stages: stages, inBedEpochs: inBed.filter { $0 }.count, counts: counts)
    }

    /// No 30-s flicker: 9-epoch majority vote over the sleep stages (ties: light, then deep), then short runs
    /// (awake < 2 epochs, sleep stages < 4 epochs) take the stage of the run before them; two passes.
    static func smooth(_ st: [UInt8], inBed: [Bool]) -> [UInt8] {
        let n = st.count
        var out = st
        for i in 0..<n where st[i] != 0 {
            var counts = [0, 0, 0, 0]
            for j in max(0, i - 4)..<min(n, i + 5) where st[j] != 0 { counts[Int(st[j])] += 1 }
            var best = 1
            for k in [2, 3] where counts[k] > counts[best] { best = k }
            out[i] = UInt8(best)
        }
        for _ in 0..<2 {
            var runs = runLengths(out)
            var pos = 0
            for k in runs.indices {
                let (s, len) = runs[k]
                let need = s == 0 ? 2 : 4
                if len < need && k > 0 {
                    for j in pos..<(pos + len) { out[j] = runs[k - 1].0 }
                    runs[k] = (runs[k - 1].0, len)
                }
                pos += len
            }
        }
        for i in 0..<n where !inBed[i] { out[i] = 0 }
        return out
    }

    static func runLengths(_ st: [UInt8]) -> [(UInt8, Int)] {
        var runs: [(UInt8, Int)] = []
        for s in st {
            if let last = runs.last, last.0 == s { runs[runs.count - 1].1 += 1 } else { runs.append((s, 1)) }
        }
        return runs
    }

    /// Compact hypnogram: (stage, epochs) pairs, runs longer than 255 epochs split.
    static func encode(_ st: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        for (s, len) in runLengths(st) {
            var left = len
            while left > 0 {
                let k = min(255, left)
                out += [s, UInt8(k)]
                left -= k
            }
        }
        return out
    }

    struct Segment: Identifiable {
        let id: Int
        let start: Date
        let end: Date
        let stage: Int
        var name: String { SleepStages.name(stage) }
    }

    /// Decodes a stored hypnogram into time segments (for charts).
    static func segments(_ hypnogram: [UInt8], start: Int) -> [Segment] {
        var out: [Segment] = []
        var t = start
        var i = 0
        while i + 1 < hypnogram.count {
            let s = Int(hypnogram[i]), len = Int(hypnogram[i + 1])
            let end = t + len * epochS
            if let last = out.last, last.stage == s {
                out[out.count - 1] = Segment(id: last.id, start: last.start, end: Date(timeIntervalSince1970: TimeInterval(end)),
                                             stage: s)
            } else {
                out.append(Segment(id: out.count, start: Date(timeIntervalSince1970: TimeInterval(t)),
                                   end: Date(timeIntervalSince1970: TimeInterval(end)), stage: s))
            }
            t = end
            i += 2
        }
        return out
    }

    static func name(_ stage: Int) -> String { ["Awake", "Light", "Deep", "REM"][max(0, min(3, stage))] }

    /// Median of the finite values in epochs i - width/2 ..< i + width/2.
    static func rollingMedian(_ x: [Double], _ width: Int) -> [Double] {
        let n = x.count
        return (0..<n).map { i in
            let w = x[max(0, i - width / 2)..<min(n, i + width / 2)].filter { $0.isFinite }
            return median(w) ?? .nan
        }
    }

    static func median(_ v: [Double]) -> Double? {
        guard !v.isEmpty else { return nil }
        let s = v.sorted(), m = s.count / 2
        return s.count % 2 == 1 ? s[m] : (s[m - 1] + s[m]) / 2
    }

    /// Linear-interpolated percentile (numpy's default).
    static func percentile(_ v: [Double], _ p: Double) -> Double? {
        guard !v.isEmpty else { return nil }
        let s = v.sorted()
        let pos = p / 100 * Double(s.count - 1)
        let lo = Int(pos.rounded(.down)), hi = min(s.count - 1, lo + 1)
        return s[lo] + (s[hi] - s[lo]) * (pos - Double(lo))
    }
}
