import Foundation
import Whoop5Protocol

/// Sleep position (from the band's gravity direction), restlessness (movement bursts) and the morning stand-up
/// heart-rate test. Tested on the user's own nights in lab/phone_db.py before porting.

// MARK: - Sleep position

enum SleepPosition: UInt8, CaseIterable, Identifiable {
    case unknown = 0, back, left, right, stomach
    var id: UInt8 { rawValue }
    var name: String { ["Unknown", "Back", "Left side", "Right side", "Stomach"][Int(rawValue)] }
    var key: String { ["unknown", "back", "left", "right", "stomach"][Int(rawValue)] }
}

/// Your wrist's gravity direction in each sleeping position, taught once (see PositionCalibrationView).
/// The band only knows which way the WRIST faces, so positions are matched to how you lie with your usual arm pose.
enum PositionCalibration {
    static let key = "positionCalibration"

    static var vectors: [SleepPosition: [Double]] {
        get {
            guard let d = UserDefaults.standard.dictionary(forKey: key) as? [String: [Double]] else { return [:] }
            var out: [SleepPosition: [Double]] = [:]
            for p in SleepPosition.allCases { if let v = d[p.key], v.count == 3 { out[p] = v } }
            return out
        }
        set {
            var d: [String: [Double]] = [:]
            for (p, v) in newValue { d[p.key] = v }
            UserDefaults.standard.set(d, forKey: key)
        }
    }

    static var isCalibrated: Bool { vectors.count >= 2 }

    /// Nearest taught position within 50°, else unknown.
    static func classify(_ g: [Double]) -> SleepPosition {
        var best: SleepPosition = .unknown, bestAngle = 50.0
        for (p, v) in vectors {
            let a = SleepBody.angle(g, v)
            if a < bestAngle { bestAngle = a; best = p }
        }
        return best
    }
}

enum SleepBody {
    static let epochS = 30
    static let turnDegrees = 30.0       // a new hold starts when the wrist turns more than this
    static let minHoldEpochs = 4        // a position must last 2 min to count
    static let burstG = 0.05            // movement burst: dynamic acceleration above this for >= 2 s
    static let burstGapS = 10

    struct Result {
        var turns: Int
        var timeline: [UInt8]            // per 30-s epoch: SleepPosition raw value (0 when uncalibrated)
        var minutes: [String: Double]    // position key -> minutes (calibrated only)
        var bursts: Int
        var restlessMin: Double
        var asleepHours: Double
        var dipsByPosition: [String: Int]
    }

    static func unit(_ v: [Double]) -> [Double] {
        let n = (v.map { $0 * $0 }.reduce(0, +)).squareRoot()
        return n > 0 ? v.map { $0 / n } : v
    }

    static func angle(_ a: [Double], _ b: [Double]) -> Double {
        let ua = unit(a), ub = unit(b)
        let dot = max(-1, min(1, ua[0] * ub[0] + ua[1] * ub[1] + ua[2] * ub[2]))
        return acos(dot) * 180 / .pi
    }

    /// `rows` = the night's seconds while in bed (band sleep periods), `onset` = first second.
    static func analyze(_ rows: [(RecordHeader, R18)], onset: Int, spo2: [Whoop5Experimental.SpO2Window]) -> Result? {
        guard let last = rows.last else { return nil }
        let n = (Int(last.0.unix) - onset) / epochS + 1
        guard n >= 20 else { return nil }
        var sum = [[Double]](repeating: [0, 0, 0], count: n), cnt = [Int](repeating: 0, count: n)
        var bursts = 0, run = 0, lastBurst = Int.min / 2
        var restlessMinutes = Set<Int>()
        for (h, r) in rows {
            let t = Int(h.unix), i = (t - onset) / epochS
            guard i >= 0, i < n else { continue }
            let g = r.gravityG
            if g.0.isFinite && g.1.isFinite && g.2.isFinite {
                sum[i][0] += Double(g.0); sum[i][1] += Double(g.1); sum[i][2] += Double(g.2); cnt[i] += 1
            }
            if Double(r.dynamicAccelG) > burstG {
                run += 1
                if run == 2 && t - lastBurst > burstGapS { bursts += 1 }
                if run >= 2 { lastBurst = t; restlessMinutes.insert((t - onset) / 60) }
            } else { run = 0 }
        }
        // holds: runs of epochs whose direction stays within turnDegrees of the hold's (slowly updated) direction
        var holdOf = [Int](repeating: -1, count: n)
        var holds: [(start: Int, count: Int, v: [Double])] = []
        for i in 0..<n where cnt[i] > 0 {
            let g = unit(sum[i].map { $0 / Double(cnt[i]) })
            if var h = holds.last, angle(h.v, g) < turnDegrees {
                h.count += 1
                h.v = unit((0..<3).map { h.v[$0] * 0.9 + g[$0] * 0.1 })
                holds[holds.count - 1] = h
            } else {
                holds.append((i, 1, g))
            }
            holdOf[i] = holds.count - 1
        }
        let long = holds.filter { $0.count >= minHoldEpochs }
        let calibrated = PositionCalibration.isCalibrated
        var timeline = [UInt8](repeating: 0, count: n)
        var minutes: [String: Double] = [:]
        if calibrated {
            let posOfHold = holds.map { PositionCalibration.classify($0.v) }
            for i in 0..<n where holdOf[i] >= 0 {
                let p = posOfHold[holdOf[i]]
                timeline[i] = p.rawValue
                minutes[p.key, default: 0] += Double(epochS) / 60
            }
        }
        var dips: [String: Int] = [:]
        if calibrated {
            let values = spo2.compactMap(\.spo2Percent)
            let median = values.sorted().dropFirst(values.count / 2).first ?? 100
            for w in spo2 {
                guard let v = w.spo2Percent, v < 90 || v <= median - 3 else { continue }
                let i = (Int(w.startUnix) - onset) / epochS
                guard i >= 0, i < n else { continue }
                dips[SleepPosition(rawValue: timeline[i])?.key ?? "unknown", default: 0] += 1
            }
        }
        let hours = Double(n * epochS) / 3600
        return Result(turns: max(0, long.count - 1), timeline: timeline, minutes: minutes, bursts: bursts,
                      restlessMin: Double(restlessMinutes.count), asleepHours: hours, dipsByPosition: dips)
    }
}

// MARK: - Morning stand-up test

/// The jump in heart rate when you first get up and walk after waking — a daily check of how your nervous system
/// handles standing. A bigger jump than usual often means fatigue, dehydration, poor sleep or getting ill.
enum StandUpTest {
    struct Result { var at: Int; var baseline: Double; var peak: Double; var secondsToPeak: Int }

    /// `rows` = seconds from wake-up to ~3 h after. Finds the first sustained walking, the still minute before it,
    /// and the highest 5-second average heart rate in the minute after.
    static func find(_ rows: [(RecordHeader, R18)]) -> Result? {
        guard rows.count > 120 else { return nil }
        var start: Int? = nil
        for i in 0..<(rows.count - 20) {
            let walking = rows[i..<(i + 20)].filter { $0.1.activityClass == 1 || $0.1.activityClass == 2 }.count
            if walking >= 10 {
                // back up to the first strong movement within the previous 20 s (the moment you got up)
                var j = i
                for k in stride(from: i, through: max(0, i - 20), by: -1) where Double(rows[k].1.dynamicAccelG) > 0.3 { j = k }
                start = j
                break
            }
        }
        guard let s = start else { return nil }
        let t0 = Int(rows[s].0.unix)
        let before = rows.filter { Int($0.0.unix) >= t0 - 75 && Int($0.0.unix) < t0 - 10 }
        let still = before.filter { Double($0.1.dynamicAccelG) < 0.1 }.count
        let hrBefore = before.map { Double($0.1.heartRate) }.filter { (30...200).contains($0) }.sorted()
        guard hrBefore.count >= 30, Double(still) >= Double(before.count) * 0.8 else { return nil }
        let baseline = hrBefore[hrBefore.count / 2]
        let after = rows.filter { Int($0.0.unix) >= t0 && Int($0.0.unix) <= t0 + 60 }
            .map { (Int($0.0.unix), Double($0.1.heartRate)) }.filter { (30...220).contains($0.1) }
        guard after.count >= 30 else { return nil }
        var peak = 0.0, peakT = t0
        for i in 0..<max(1, after.count - 4) {
            let w = after[i..<min(after.count, i + 5)]
            let m = w.map(\.1).reduce(0, +) / Double(w.count)
            if m > peak { peak = m; peakT = w.first!.0 }
        }
        return Result(at: t0, baseline: baseline, peak: peak, secondsToPeak: peakT - t0)
    }

    static let note = "Measured automatically the first time you get up and walk after waking: your heart rate lying "
        + "still in bed vs the highest it reaches in the first minute. Compare with your usual — a jump 10+ bpm bigger "
        + "than usual often comes with fatigue, dehydration, poor sleep, alcohol or getting ill. Not a diagnosis."
}
