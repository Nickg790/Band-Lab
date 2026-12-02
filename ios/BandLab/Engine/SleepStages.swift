import Foundation
import Whoop5Protocol

/// Sleep stages (awake / light / deep / REM) per 30-second epoch — an ESTIMATE, not a sleep-lab measurement.
///
/// Two steps, so the per-epoch source can be swapped:
///  1. A probability source gives [wake, light, deep, REM] per epoch:
///     - primary: `SleepStageModel` (trees trained on PhysioNet sleep-lab nights from heart rate + movement;
///       leave-one-person-out 59 % of epochs right across 4 stages, kappa 0.36) — see lab/psg_train.py;
///     - fallback when that model is not bundled: an interpretable heuristic from band HRV / heart rate.
///  2. Structure on top: epochs outside the band's sleep periods are awake, the band's awake rule raises the wake
///     probability, and a ~90-min sleep-cycle model anchored at sleep onset (cycle 80–110 min, fitted per night)
///     nudges deep toward early cycles / the first third of the night and REM toward the end of each cycle, more and
///     longer later; REM in the first hour is penalised. For the lab model this is a LIGHT prior (x0.35 in log
///     space, soft REM penalty) followed by the model's own Viterbi; the heuristic uses it at full weight with a
///     duration-aware Viterbi. Then: light gaps < 3 min between two same-stage bouts are merged, deep / REM bouts
///     < 5 min become light, and if the night's deep or REM share is far from this person's usual WHOOP split
///     (deviations beyond 5 points are halved; deep kept within 15–35 %, REM within 12–30 %) that night's deep / REM
///     log-odds are shifted until the shares match.
/// Twin of lab/sleep_stages.py — keep the constants in step; method notes and before/after numbers in
/// lab/SLEEP_STAGES.md.
enum SleepStages {
    static let epochS = 30
    static let windowEpochs = 10            // rolling features over 5 minutes (epochs i-4 ... i+5)
    static let baselineEpochs = 120         // 60-minute local baselines
    static let awakeStateFrac = 0.5
    static let moveG = 0.05

    // Sleep-cycle model
    static let cycleMinChoices = [80, 85, 90, 95, 100, 105, 110]
    static let cycleFitPenalty = 0.02       // per minute away from 90, per asleep epoch
    static let remLatencyH = 1.0
    static let deepCenter = 0.35, deepHalf = 0.35           // deep bump over cycle phase 0 ... 0.7
    static let remW0 = 0.15, remWStep = 0.08, remWMax = 0.45 // REM window: last 15 % of cycle 1, +8 % per cycle
    static let remEdge = 0.08
    static let deepFullF = 1.0 / 3, deepZeroF = 0.6          // deep weight 1 in the first third, 0 from 60 % on
    static let pDeepAmp = 2.0, pDeepLate = 2.5
    static let pREMAmp = 3.0

    // Lab model: structure as a light prior on top of its log-probabilities
    static let modelPriorWeight = 0.35
    static let modelREMEarly = 3.0          // log-penalty on REM in the first hour (soft)
    static let awakeRuleBoost = 1.5         // log-boost of wake where the band's awake rule fires (in bed)

    // Heuristic decoder
    static let switchPenalty = 2.0
    static let deepREMPenalty = 6.0
    static let minDeepEp = 10, minREMEp = 10, minLightEp = 2
    static let typicalBoutEp = 20
    static let shortBoutPenalty = 3.0
    static let mergeGapEp = 6

    // Per-night totals: shares of asleep time pulled toward the usual WHOOP split when extreme
    static let shrinkFree = 0.05, shrinkK = 0.5
    static let deepRange = (0.15, 0.35)
    static let remRange = (0.12, 0.30)

    // Heuristic source, calibrated in lab/sleep_stages.py on 5 band nights (Nov 26 – Dec 2 2026)
    static let thDeep = -0.512
    static let thREM = 0.568
    static let hrWakeBpm = 11.22
    // Feature scales (pooled mean, SD) for z-scores
    static let rmDevScale = (-0.001, 0.13)
    static let hrDevScale = (1.061, 2.617)
    static let hrRelScale = (6.065, 4.507)
    static let hrSDScale = (2.231, 2.263)

    /// Long-term WHOOP averages (553 nights, shares of asleep time); fallback when no WHOOP stage minutes are
    /// imported.
    static let whoopLight = 0.476, whoopDeep = 0.309, whoopREM = 0.215

    static let neg = -1e12

    struct Result {
        var start: Int              // unix s of epoch 0
        var stages: [UInt8]         // per epoch: 0 awake, 1 light, 2 deep, 3 REM
        var inBedEpochs: Int
        var counts: [Int]           // in-bed epochs per stage
        var source = "heuristic"    // "lab model" or "heuristic"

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
        var accSum = [Double](repeating: 0, count: n), accN = [Double](repeating: 0, count: n)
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
            if a.isFinite { acc[i] = max(acc[i], a); accSum[i] += a; accN[i] += 1 }
            if r.bandState != "SLEEP" { notSleep[i] += 1 }
            rr[i].append(contentsOf: r.rrMs)
        }
        let inBed: [Bool] = (0..<n).map { i in
            let mid = onset + i * epochS + epochS / 2
            return periods.contains { $0.0 <= mid && mid <= $0.1 }
        }
        let hr: [Double] = (0..<n).map { hrN[$0] > 0 ? hrSum[$0] / hrN[$0] : .nan }
        let move: [Double] = (0..<n).map { accN[$0] > 0 ? accSum[$0] / accN[$0] : .nan }
        let nsFrac: [Double] = (0..<n).map { secs[$0] > 0 ? notSleep[$0] / secs[$0] : 1 }
        let validHR = (0..<n).filter { inBed[$0] && !hr[$0].isNaN }.map { hr[$0] }
        let hrLow = percentile(validHR, 5) ?? 50

        // band awake rule: out of bed, band not in its sleep state, or moving with a heart-rate surge
        let awRaw: [Bool] = (0..<n).map { i in
            let moving = acc[i] >= moveG || (i > 0 && acc[i - 1] >= moveG) || (i + 1 < n && acc[i + 1] >= moveG)
            let surge = !hr[i].isNaN && hr[i] - hrLow >= hrWakeBpm
            return !inBed[i] || nsFrac[i] >= awakeStateFrac || (moving && surge)
        }

        let model: NightModel
        var source = "lab model"
        if SleepStageModel.available, let p = SleepStageModel.probabilities(hr: hr, move: move), p.count == n {
            model = modelNight(p, awRaw: awRaw, inBed: inBed)
        } else {
            source = "heuristic"
            let s = heuristicSignals(hr: hr, rr: rr, hrLow: hrLow)
            model = heuristicNight(heuristicProbabilities(sigD: s.deep, sigR: s.rem, awRaw: awRaw), inBed: inBed)
        }
        let stages = model.finalStages(usual: usualSplit())
        var counts = [0, 0, 0, 0]
        for i in 0..<n where inBed[i] { counts[Int(stages[i])] += 1 }
        return Result(start: onset, stages: stages, inBedEpochs: inBed.filter { $0 }.count, counts: counts,
                      source: source)
    }

    // MARK: probability sources

    /// Heuristic signal parts (z units): deep = HRV up − heart rate up − ½ irregularity − ½ heart rate above the
    /// night's low; REM = irregularity + ½ heart rate up − ½ HRV up. Rolling 5-min features vs 60-min local medians.
    static func heuristicSignals(hr: [Double], rr: [[Int]], hrLow: Double) -> (deep: [Double], rem: [Double]) {
        let n = hr.count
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
        var sigD = [Double](repeating: 0, count: n), sigR = sigD
        for i in 0..<n {
            let rmz = z(log(rm[i] / rmBase[i]), rmDevScale), devz = z(hrW[i] - hrBase[i], hrDevScale)
            let relz = z(hrW[i] - hrLow, hrRelScale), sdz = z(sdW[i], hrSDScale)
            sigD[i] = rmz - devz - 0.5 * sdz - 0.5 * relz
            sigR[i] = sdz + 0.5 * devz - 0.5 * rmz
        }
        return (sigD, sigR)
    }

    /// Heuristic probability source: wake from the awake rule, sleep stages from a softmax of (light 0,
    /// deep signal − thDeep, REM signal − thREM), so log(P(deep) / P(light)) = deep signal − thDeep.
    static func heuristicProbabilities(sigD: [Double], sigR: [Double], awRaw: [Bool]) -> [[Double]] {
        (0..<awRaw.count).map { i -> [Double] in
            let w = awRaw[i] ? 1 - 1e-6 : 1e-6
            let e = [1, exp(sigD[i] - thDeep), exp(sigR[i] - thREM)]
            let t = e.reduce(0, +)
            return [w] + e.map { $0 / t * (1 - w) }
        }
    }

    // MARK: structure on top of the probabilities

    /// Decoder for one night: `decode(biasDeep, biasREM)` -> stages (log-odds shifts used by the share check).
    struct NightModel {
        let decode: (Double, Double) -> [UInt8]

        /// Decode as is; if this night's deep / REM share is far from the person's usual split, shift its deep / REM
        /// log-odds so the shares land on the shrunk targets.
        func finalStages(usual: (deep: Double, rem: Double)) -> [UInt8] {
            let st = decode(0, 0)
            let (d, r) = SleepStages.shares(st)
            let td = SleepStages.shrink(d, usual.deep, SleepStages.deepRange)
            let tr = SleepStages.shrink(r, usual.rem, SleepStages.remRange)
            if abs(td - d) < 0.005 && abs(tr - r) < 0.005 { return st }
            var bd = 0.0, br = 0.0
            for _ in 0..<2 {
                if abs(SleepStages.shares(decode(bd, br)).0 - td) >= 0.005 {
                    let b = br
                    bd = SleepStages.solveBias(td) { SleepStages.shares(decode($0, b)).0 }
                }
                if abs(SleepStages.shares(decode(bd, br)).1 - tr) >= 0.005 {
                    let b = bd
                    br = SleepStages.solveBias(tr) { SleepStages.shares(decode(b, $0)).1 }
                }
            }
            return decode(bd, br)
        }
    }

    /// Lab model + light structure prior, then the model's own Viterbi and the bout clean-up.
    static func modelNight(_ probs: [[Double]], awRaw: [Bool], inBed: [Bool]) -> NightModel {
        let n = probs.count
        var lp: [[Double]] = probs.map { row in row.map { log(max($0, 1e-9)) } }
        for i in 0..<n where awRaw[i] && inBed[i] { lp[i][0] += awakeRuleBoost }
        let wakeLikely: [Bool] = lp.map { l in
            let e = l.map { exp($0) }
            return e[0] / e.reduce(0, +) >= 0.5
        }
        let aw = smoothAwake(wakeLikely, inBed: inBed)
        let pri = cyclePriors(lD: lp.map { $0[2] - $0[1] }, lR: lp.map { $0[3] - $0[1] }, aw: aw)
        let pd = pri.deep.map { modelPriorWeight * $0 }
        let pr = pri.rem.map { $0 <= neg / 2 ? -modelREMEarly : modelPriorWeight * $0 }
        let lpFixed = lp
        return NightModel { bd, br in
            let p: [[Double]] = (0..<n).map { i -> [Double] in
                guard inBed[i] else { return [1, 0, 0, 0] }
                var l = lpFixed[i]
                l[2] += pd[i] + bd
                l[3] += pr[i] + br
                let m = l.max() ?? 0
                let e = l.map { exp($0 - m) }
                let t = e.reduce(0, +)
                return e.map { $0 / t }
            }
            return SleepStages.cleanup(SleepStageModel.smooth(p), inBed: inBed)
        }
    }

    /// Heuristic probabilities + full-weight structure prior, decoded with the duration-aware Viterbi below.
    static func heuristicNight(_ probs: [[Double]], inBed: [Bool]) -> NightModel {
        let n = probs.count
        let aw = smoothAwake(probs.map { $0[0] >= 0.5 }, inBed: inBed)
        let lD = probs.map { log(max($0[2], 1e-12) / max($0[1], 1e-12)) }
        let lR = probs.map { log(max($0[3], 1e-12) / max($0[1], 1e-12)) }
        let pri = cyclePriors(lD: lD, lR: lR, aw: aw)
        return NightModel { bd, br in
            let eD = (0..<n).map { lD[$0] + pri.deep[$0] + bd }
            let eR = (0..<n).map { lR[$0] + pri.rem[$0] + br }
            return SleepStages.cleanup(SleepStages.viterbi(eD, eR, aw: aw), inBed: inBed)
        }
    }

    /// No 30-s flicker in the awake mask (out of bed is always awake): single awake epochs inside sleep -> asleep,
    /// then single asleep epochs between awake ones -> awake.
    static func smoothAwake(_ a: [Bool], inBed: [Bool]) -> [Bool] {
        var aw: [Bool] = (0..<a.count).map { a[$0] || !inBed[$0] }
        let n = aw.count
        guard n >= 3 else { return aw }
        for i in 1..<(n - 1) where aw[i] && !aw[i - 1] && !aw[i + 1] && inBed[i] { aw[i] = false }
        for i in 1..<(n - 1) where !aw[i] && aw[i - 1] && aw[i + 1] { aw[i] = true }
        return aw
    }

    /// The person's usual split (deep, REM shares of asleep) from the imported WHOOP days with stage minutes
    /// (ratio of sums, >= 14 nights), else the long-term constants. Cached for an hour.
    static func usualSplit() -> (deep: Double, rem: Double) {
        usualLock.lock()
        defer { usualLock.unlock() }
        if let c = usualCache, Date().timeIntervalSince(c.at) < 3600 { return (c.deep, c.rem) }
        var l = 0.0, d = 0.0, r = 0.0, nights = 0
        for day in Store.shared.whoopDays() {
            guard let a = day.lightMin, let b = day.deepMin, let c = day.remMin, a + b + c > 0 else { continue }
            l += a; d += b; r += c; nights += 1
        }
        var deep = whoopDeep, rem = whoopREM
        if nights >= 14 { deep = d / (l + d + r); rem = r / (l + d + r) }
        usualCache = (Date(), deep, rem)
        return (deep, rem)
    }
    private static let usualLock = NSLock()
    private static var usualCache: (at: Date, deep: Double, rem: Double)?

    // MARK: cycle model

    /// Additive priors (score units) from hours since sleep onset, fraction of the sleep period and cycle length.
    static func priors(tH: Double, frac: Double, cycleMin: Int) -> (deep: Double, rem: Double) {
        let c = Double(cycleMin) / 60
        let k = (tH / c).rounded(.down)
        let phase = tH / c - k
        // deep: bump early in each cycle, weighted down from the end of the first third of the night
        let wd = min(1, max(0, (deepZeroF - frac) / (deepZeroF - deepFullF)))
        let dd = min(1, abs(phase - deepCenter) / deepHalf)
        let deep = pDeepAmp * (0.5 + 0.5 * cos(.pi * dd)) * wd - 1 - pDeepLate * (1 - wd)
        // REM: window at the end of cycle k, wider each cycle, stronger later in the night
        let w = min(remWMax, remW0 + remWStep * k)
        let dr = min(1, max(0, (abs(phase - (1 - w / 2)) - (w / 2 - remEdge)) / (2 * remEdge)))
        let rem = tH < remLatencyH ? neg : pREMAmp * (0.5 + 0.5 * cos(.pi * dr)) * (0.4 + 0.6 * frac) - 1
        return (deep, rem)
    }

    /// Per-epoch cycle priors for a night: clock anchored at sleep onset (first asleep epoch), fraction of the sleep
    /// period up to the final wake, and the cycle length whose deep / REM timing best matches the night's (centred)
    /// deep / REM log-odds; prefers 90 min.
    static func cyclePriors(lD: [Double], lR: [Double], aw: [Bool]) -> (deep: [Double], rem: [Double], cycleMin: Int) {
        let n = aw.count
        var tH = [Double](repeating: 0, count: n), frac = tH
        if let i0 = aw.firstIndex(of: false), let i1 = aw.lastIndex(of: false) {
            let span = Double(i1 - i0 + 1)
            for i in 0..<n {
                let rel = Double(i - i0) + 0.5
                tH[i] = max(0, rel * Double(epochS) / 3600)
                frac[i] = min(1, max(0, rel / span))
            }
        }
        var cycleMin = 90
        let asleep = (0..<n).filter { !aw[$0] }
        if asleep.count >= 20 {
            let mD = asleep.reduce(0.0) { $0 + lD[$1] } / Double(asleep.count)
            let mR = asleep.reduce(0.0) { $0 + lR[$1] } / Double(asleep.count)
            var bestV = -Double.infinity
            for cm in cycleMinChoices {
                var v = 0.0
                for i in asleep {
                    let p = priors(tH: tH[i], frac: frac[i], cycleMin: cm)
                    v += (lD[i] - mD) * p.deep + (lR[i] - mR) * (p.rem <= neg / 2 ? -1 : p.rem)
                }
                v -= cycleFitPenalty * Double(abs(cm - 90)) * Double(asleep.count)
                if v > bestV { cycleMin = cm; bestV = v }
            }
        }
        var pd = [Double](repeating: 0, count: n), pr = pd
        for i in 0..<n {
            let p = priors(tH: tH[i], frac: frac[i], cycleMin: cycleMin)
            pd[i] = p.deep; pr[i] = p.rem
        }
        return (pd, pr, cycleMin)
    }

    // MARK: decoder

    // Viterbi states: 0 awake; light chain L0 ..< D0; deep chain D0 ..< R0; REM chain R0 ..< nStates. State j of a
    // chain = (j+1)-th epoch of the bout; the last state repeats. A bout may end from state >= its minimum (paying
    // shortBoutPenalty if shorter than typicalBoutEp) or at a forced awakening.
    static let L0 = 1
    static let D0 = L0 + minLightEp
    static let R0 = D0 + typicalBoutEp
    static let nStates = R0 + typicalBoutEp

    static func stateStage(_ s: Int) -> UInt8 { s == 0 ? 0 : s < D0 ? 1 : s < R0 ? 2 : 3 }

    /// Best stage path: sum of per-epoch scores (light 0, deep eD, REM eR) minus switchPenalty per change between
    /// sleep stages (deepREMPenalty for deep <-> REM) and shortBoutPenalty per deep / REM bout under 10 min, with
    /// minimum bout lengths. Awake epochs are forced (and may cut any bout short).
    static func viterbi(_ eD: [Double], _ eR: [Double], aw: [Bool]) -> [UInt8] {
        let n = aw.count, ns = nStates, p = switchPenalty
        let lm = D0 - 1, dm = R0 - 1, rm = ns - 1
        guard n > 0 else { return [] }
        var prev = [Double](repeating: neg, count: ns)
        prev[0] = 0
        var cur = prev
        var back = [Int16](repeating: 0, count: n * ns)

        func bestExit(_ c0: Int, _ minEp: Int) -> (Int, Double) {
            var b = -1, v = neg
            for j in (minEp - 1)..<typicalBoutEp {
                let x = prev[c0 + j] - (j < typicalBoutEp - 1 ? shortBoutPenalty : 0)
                if x > v { b = c0 + j; v = x }
            }
            return (b, v)
        }
        // first candidate wins ties (same order as the Python twin)
        func pick(_ a: (Int, Double), _ b: (Int, Double), _ c: (Int, Double)) -> (Int, Double) {
            var best = a
            if b.1 > best.1 { best = b }
            if c.1 > best.1 { best = c }
            return best
        }

        for i in 0..<n {
            for s in 0..<ns { cur[s] = neg }
            let o = i * ns
            if aw[i] {
                var b = 0
                for s in 1..<ns where prev[s] > prev[b] { b = s }
                cur[0] = prev[b]; back[o] = Int16(b)
            } else {
                let ed = eD[i], er = eR[i]
                let dx = bestExit(D0, minDeepEp), rx = bestExit(R0, minREMEp)
                // light (score 0): from awake (free) or after a deep / REM bout
                var c = pick((0, prev[0]), (dx.0, dx.1 - p), (rx.0, rx.1 - p))
                cur[L0] = c.1; back[o + L0] = Int16(c.0)
                for s in (L0 + 1)..<D0 { cur[s] = prev[s - 1]; back[o + s] = Int16(s - 1) }
                if prev[lm] > cur[lm] { cur[lm] = prev[lm]; back[o + lm] = Int16(lm) }
                // deep
                c = pick((lm, prev[lm] - p), (0, prev[0] - p), (rx.0, rx.1 - deepREMPenalty))
                cur[D0] = c.1 + ed; back[o + D0] = Int16(c.0)
                for s in (D0 + 1)..<R0 { cur[s] = prev[s - 1] + ed; back[o + s] = Int16(s - 1) }
                if prev[dm] + ed > cur[dm] { cur[dm] = prev[dm] + ed; back[o + dm] = Int16(dm) }
                // REM
                c = pick((lm, prev[lm] - p), (0, prev[0] - p), (dx.0, dx.1 - deepREMPenalty))
                cur[R0] = c.1 + er; back[o + R0] = Int16(c.0)
                for s in (R0 + 1)..<ns { cur[s] = prev[s - 1] + er; back[o + s] = Int16(s - 1) }
                if prev[rm] + er > cur[rm] { cur[rm] = prev[rm] + er; back[o + rm] = Int16(rm) }
            }
            swap(&prev, &cur)
        }
        var s = 0
        for k in 1..<ns where prev[k] > prev[s] { s = k }
        var out = [UInt8](repeating: 0, count: n)
        for i in stride(from: n - 1, through: 0, by: -1) {
            out[i] = stateStage(s)
            s = max(0, Int(back[i * ns + s]))
        }
        return out
    }

    /// Light gaps < 3 min between two deep (or two REM) bouts are merged into them; deep / REM runs still shorter
    /// than the minimum (only possible next to an awakening) become light; out of bed is awake.
    static func cleanup(_ st: [UInt8], inBed: [Bool]) -> [UInt8] {
        var out = st
        let runs = runLengths(out)
        var pos = 0
        for k in runs.indices {
            let (s, len) = runs[k]
            if s == 1, k > 0, k < runs.count - 1, len < mergeGapEp, runs[k - 1].0 == runs[k + 1].0,
               runs[k - 1].0 == 2 || runs[k - 1].0 == 3 {
                for j in pos..<(pos + len) { out[j] = runs[k - 1].0 }
            }
            pos += len
        }
        pos = 0
        for (s, len) in runLengths(out) {
            if (s == 2 && len < minDeepEp) || (s == 3 && len < minREMEp) {
                for j in pos..<(pos + len) { out[j] = 1 }
            }
            pos += len
        }
        for i in out.indices where !inBed[i] { out[i] = 0 }
        return out
    }

    /// (deep, REM) shares of the asleep epochs.
    static func shares(_ st: [UInt8]) -> (Double, Double) {
        var asleep = 0, deep = 0, rem = 0
        for s in st where s > 0 {
            asleep += 1
            if s == 2 { deep += 1 } else if s == 3 { rem += 1 }
        }
        let a = Double(max(1, asleep))
        return (Double(deep) / a, Double(rem) / a)
    }

    /// Per-night target share: deviations up to shrinkFree from the average are kept, half of the rest, then
    /// clamped to the range.
    static func shrink(_ raw: Double, _ avg: Double, _ range: (Double, Double)) -> Double {
        var d = raw - avg
        if abs(d) > shrinkFree { d = (d < 0 ? -1 : 1) * (shrinkFree + shrinkK * (abs(d) - shrinkFree)) }
        return min(range.1, max(range.0, avg + d))
    }

    /// Bias at which the increasing (but stepwise: whole bouts flip) share fn(bias) is closest to target;
    /// bisection over -4 ... 4, keeping the best value tried.
    static func solveBias(_ target: Double, _ fn: (Double) -> Double) -> Double {
        var lo = -4.0, hi = 4.0
        var best = 0.0, bestErr = abs(fn(0) - target)
        for _ in 0..<14 {
            let m = (lo + hi) / 2
            let v = fn(m)
            if abs(v - target) < bestErr { best = m; bestErr = abs(v - target) }
            if v < target { lo = m } else { hi = m }
        }
        return best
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
