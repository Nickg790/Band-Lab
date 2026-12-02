import Foundation
import Whoop5Protocol

/// Irregular-rhythm screen from the band's beat-to-beat (R-R) intervals. A heads-up to show a doctor, never a
/// diagnosis — the band is not a medical device and optical beat timing can be fooled.
///
/// Only checked while asleep and still (movement spoils optical beat timing). Windows of 64 beats; a window is
/// irregular when the beat-to-beat variation is high (RMSSD / mean R-R > 0.10) AND more than 35 % of beats are > 15 %
/// off their 9-beat median (scattered irregularity, not one artifact). Only runs of >= 3 consecutive irregular
/// windows (several minutes) count. Tuned on this user's own data: 0 of 1,483 sleeping windows flagged (~26 h).
/// Twin of lab/rhythm.py.
enum Rhythm {
    static let beats = 64
    static let nrmssdMin = 0.10
    static let offShareMin = 0.35
    static let offTolerance = 0.15
    static let stillG = 0.05
    static let sustainedWindows = 3

    struct Result { var checkedMin: Double; var irregularMin: Double }

    static func check<S: Sequence>(_ rows: S) -> Result? where S.Element == (RecordHeader, R18) {
        var windows: [(t: Int, seconds: Double, irregular: Bool)] = []
        var buf: [Double] = [], t0 = 0
        var last: Int? = nil
        for (h, r) in rows {
            let t = Int(h.unix)
            let a = Double(r.dynamicAccelG)
            let usable = r.bandState == "SLEEP" && a.isFinite && a <= stillG
            if !usable { buf = []; last = nil; continue }
            if let l = last, t - l > 2 { buf = [] }
            for x in r.rrMs where (300...2000).contains(x) {
                if buf.isEmpty { t0 = t }
                buf.append(Double(x))
                if buf.count == beats {
                    windows.append((t0, buf.reduce(0, +) / 1000, irregular(buf)))
                    buf = []
                }
            }
            last = t
        }
        guard !windows.isEmpty else { return nil }
        var irregularS = 0.0, run: [Double] = []
        var prevT: Int? = nil
        func flush() {
            if run.count >= sustainedWindows { irregularS += run.reduce(0, +) }
            run = []
        }
        for w in windows {
            if let p = prevT, w.t - p > 120 { flush() }
            if w.irregular { run.append(w.seconds) } else { flush() }
            prevT = w.t
        }
        flush()
        return Result(checkedMin: windows.reduce(0) { $0 + $1.seconds } / 60, irregularMin: irregularS / 60)
    }

    static func irregular(_ rr: [Double]) -> Bool {
        let mean = rr.reduce(0, +) / Double(rr.count)
        var sq = 0.0
        for i in 1..<rr.count { let d = rr[i] - rr[i - 1]; sq += d * d }
        let nrmssd = (sq / Double(rr.count - 1)).squareRoot() / mean
        guard nrmssd > nrmssdMin else { return false }
        var off = 0
        for i in rr.indices {
            let nb = rr[max(0, i - 4)..<min(rr.count, i + 5)].sorted()
            let med = nb[nb.count / 2]
            if abs(rr[i] - med) > offTolerance * med { off += 1 }
        }
        return Double(off) / Double(rr.count) > offShareMin
    }

    static let note = "Checked only while you sleep and lie still. A heads-up, not a diagnosis: the band isn't a medical "
        + "device and can be fooled. If irregular rhythm shows up on several nights, or you feel palpitations, dizziness "
        + "or shortness of breath, see a doctor."
}
