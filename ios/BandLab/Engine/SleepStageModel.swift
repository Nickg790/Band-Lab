import Foundation

/// Sleep-stage model trained on real sleep-lab nights (PhysioNet: 31 people, stages scored by sleep technicians
/// from polysomnography) — lab/psg_train.py. Inputs are only what the band also measures: heart rate and wrist
/// movement per 30-second epoch. Leave-one-person-out test: 59% of epochs match the lab exactly across 4 stages
/// (kappa 0.36), stage shares within a few points of the lab. Features MUST match `features()` in psg_train.py.
enum SleepStageModel {
    private struct Model: Decodable {
        let features: [String]
        let baseline: [Double]
        let trees: [[[Node]]]            // [iteration][class][node]
        let windows: [Int]
        let viterbi_stay: Double
    }
    /// [feature, threshold, left, right, isLeaf, value, missingGoesLeft]
    private struct Node: Decodable {
        let f: Int, th: Double, l: Int, r: Int, leaf: Bool, v: Double, missLeft: Bool
        init(from d: Decoder) throws {
            var c = try d.unkeyedContainer()
            f = try c.decode(Int.self); th = try c.decode(Double.self)
            l = try c.decode(Int.self); r = try c.decode(Int.self)
            leaf = try c.decode(Bool.self); v = try c.decode(Double.self); missLeft = try c.decode(Bool.self)
        }
    }

    private static let model: Model? = {
        guard let url = Bundle.main.url(forResource: "stage_model", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Model.self, from: data)
    }()

    static var available: Bool { model != nil }

    /// Per-epoch probabilities [wake, light, deep, REM]. `hr` = mean bpm per epoch, `move` = movement per epoch
    /// (NaN where missing). Returns nil when the model isn't bundled.
    static func probabilities(hr: [Double], move: [Double]) -> [[Double]]? {
        guard let m = model, hr.count == move.count, !hr.isEmpty else { return nil }
        let cols = features(hr: hr, move: move, windows: m.windows)
        let idx = m.features.map { cols[$0] }
        guard !idx.contains(where: { $0 == nil }) else { return nil }
        let X = idx.map { $0! }
        let n = hr.count, k = m.baseline.count
        var out = [[Double]](repeating: [], count: n)
        var x = [Double](repeating: 0, count: X.count)
        for i in 0..<n {
            for j in 0..<X.count { x[j] = X[j][i] }
            var s = m.baseline
            for it in m.trees {
                for c in 0..<k {
                    let nodes = it[c]
                    var p = 0
                    while !nodes[p].leaf {
                        let nd = nodes[p], v = x[nd.f]
                        p = v.isNaN ? (nd.missLeft ? nd.l : nd.r) : (v <= nd.th ? nd.l : nd.r)
                    }
                    s[c] += nodes[p].v
                }
            }
            let mx = s.max() ?? 0
            let e = s.map { Foundation.exp($0 - mx) }
            let t = e.reduce(0, +)
            out[i] = e.map { $0 / t }
        }
        return out
    }

    /// Most likely stage sequence: stages persist, every switch costs probability (no 30-second flicker).
    static func smooth(_ p: [[Double]], stay: Double? = nil) -> [UInt8] {
        guard let first = p.first else { return [] }
        let k = first.count
        let st = stay ?? model?.viterbi_stay ?? 0.92
        let lStay = Foundation.log(st), lMove = Foundation.log((1 - st) / Double(k - 1))
        var score = first.map { Foundation.log($0 + 1e-9) }
        var back = [[Int]](repeating: [Int](repeating: 0, count: k), count: p.count)
        for i in 1..<p.count {
            var next = [Double](repeating: -.infinity, count: k)
            for to in 0..<k {
                var best = -Double.infinity, arg = 0
                for from in 0..<k {
                    let v = score[from] + (from == to ? lStay : lMove)
                    if v > best { best = v; arg = from }
                }
                next[to] = best + Foundation.log(p[i][to] + 1e-9)
                back[i][to] = arg
            }
            score = next
        }
        var path = [UInt8](repeating: 0, count: p.count)
        var cur = score.indices.max { score[$0] < score[$1] } ?? 0
        path[p.count - 1] = UInt8(cur)
        for i in stride(from: p.count - 1, to: 0, by: -1) { cur = back[i][cur]; path[i - 1] = UInt8(cur) }
        return path
    }

    // MARK: features — same as psg_train.py

    private static func nanMedian(_ x: [Double]) -> Double {
        let v = x.filter { !$0.isNaN }.sorted()
        guard !v.isEmpty else { return .nan }
        return v.count % 2 == 1 ? v[v.count / 2] : (v[v.count / 2 - 1] + v[v.count / 2]) / 2
    }

    private static func nanStd(_ x: [Double]) -> Double {
        let v = x.filter { !$0.isNaN }
        guard !v.isEmpty else { return .nan }
        let m = v.reduce(0, +) / Double(v.count)
        return (v.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(v.count)).squareRoot()
    }

    private static func z(_ x: [Double]) -> [Double] {
        let m = nanMedian(x), s = nanStd(x) + 1e-6
        return x.map { ($0 - m) / s }
    }

    private static func pct(_ x: [Double]) -> [Double] {
        let med = nanMedian(x)
        let filled = x.map { $0.isNaN ? med : $0 }
        let order = filled.indices.sorted { filled[$0] < filled[$1] }
        var rank = [Double](repeating: 0, count: x.count)
        let d = Double(max(1, x.count - 1))
        for (r, i) in order.enumerated() { rank[i] = Double(r) / d }
        return rank
    }

    private static func roll(_ x: [Double], _ w: Int, _ fn: ([Double]) -> Double) -> [Double] {
        let h = w / 2, n = x.count
        return (0..<n).map { i in
            let s = x[max(0, i - h)..<min(n, i + h + 1)].filter { !$0.isNaN }
            return s.isEmpty ? .nan : fn(s)
        }
    }

    private static func features(hr: [Double], move: [Double], windows: [Int]) -> [String: [Double]] {
        let n = hr.count
        let actL = move.map { Foundation.log1p(($0.isNaN ? 0 : $0) * 100) }
        let hz = z(hr), az = z(actL)
        let mean: ([Double]) -> Double = { $0.reduce(0, +) / Double($0.count) }
        let std: ([Double]) -> Double = { v in
            let m = v.reduce(0, +) / Double(v.count)
            return (v.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(v.count)).squareRoot()
        }
        let d = Double(max(1, n - 1))
        var F: [String: [Double]] = [
            "hr_z": hz, "hr_pct": pct(hr), "act_z": az, "act_pct": pct(actL),
            "frac_night": (0..<n).map { Double($0) / d }, "mins": (0..<n).map { Double($0) * 0.5 },
        ]
        for w in windows {
            F["hr_mean_\(w)"] = roll(hz, w, mean)
            F["hr_std_\(w)"] = roll(hz, w, std)
            F["act_mean_\(w)"] = roll(az, w, mean)
            F["act_max_\(w)"] = roll(az, w, { $0.max() ?? .nan })
        }
        let hz0 = hz.map { $0.isNaN ? 0 : $0 }
        F["hr_diff"] = [0] + (1..<max(1, n)).map { hz0[$0] - hz0[$0 - 1] }
        return F
    }
}
