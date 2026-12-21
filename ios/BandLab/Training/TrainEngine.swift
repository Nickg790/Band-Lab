import Foundation

// Workout data and the weight-suggestion engine for the Train tab. Foundation only, so it can be unit-tested
// off the phone. Weights are in lb; dumbbell weights are per hand.

enum Effort: String, Codable, CaseIterable, Identifiable {
    case easy, med, hard, fail
    var id: String { rawValue }
    var label: String {
        switch self { case .easy: return "Easy"; case .med: return "Medium"; case .hard: return "Hard"; case .fail: return "Failed" }
    }
    var detail: String {
        switch self { case .easy: return "3+ left"; case .med: return "1–2 left"; case .hard: return "0 left"; case .fail: return "missed" }
    }
}

struct TSet: Codable, Equatable {
    var w: String = ""
    var r: String = ""
    var done = false
    var effort: Effort? = nil
    var doneAt: Date? = nil
    /// Highest heart rate during the set (the 90 s before it was checked off).
    var peakHR: Int? = nil
    /// Heart-rate drop in the first minute of rest after the set (a recovery marker: bigger is fitter).
    var drop60: Int? = nil

    var weight: Double { Double(w.replacingOccurrences(of: ",", with: ".")) ?? 0 }
    var reps: Int { Int(r) ?? 0 }
}

struct TExercise: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var group: MuscleGroup
    var reps: String
    var note: String
    var extra = false
    var sets: [TSet]
    /// One set was taken off for a red recovery day (so "undo" knows where to put it back).
    var trimmed: Bool? = nil

    init(name: String, sets: Int, reps: String, note: String = "", extra: Bool = false, group: MuscleGroup? = nil) {
        self.name = name
        self.group = group ?? TrainPlan.group(of: name)
        self.reps = reps
        self.note = note
        self.extra = extra
        self.sets = Array(repeating: TSet(), count: max(1, min(10, sets)))
    }

    var doneCount: Int { sets.filter(\.done).count }
    var allDone: Bool { sets.allSatisfy(\.done) }
    var range: RepRange? { RepRange(reps) }
    var bodyweight: Bool { TrainPlan.isBodyweight(name) }
}

/// The workout on screen (saved as you go).
struct TDraft: Codable, Equatable {
    var date: String
    var day: String
    var title: String
    var why: String = ""
    var ex: [TExercise]
    var startedAt: Date? = nil
    /// Sets were trimmed for a red recovery day (shown so you can undo it).
    var lighter = false
}

/// A finished workout.
struct TWorkout: Codable, Identifiable, Equatable {
    var id: String
    var date: String
    var day: String
    var title: String
    var ex: [TExercise]
    var sets: Int
    var startedAt: Date
    var finishedAt: Date
    var avgHR: Double? = nil
    var maxHR: Double? = nil
    var zoneMinutes: [Double]? = nil
    var strain: Double? = nil
    var calories: Double? = nil
    /// Heart rate every 10 s during the workout, for the chart.
    var hrSeries: [Int]? = nil
    var prs: [String]? = nil
    var recovery: Double? = nil      // that morning's recovery, for "how you trained vs how you'd recovered"

    var minutes: Double { finishedAt.timeIntervalSince(startedAt) / 60 }
}

/// A morning weigh-in.
struct BodyEntry: Codable, Equatable, Identifiable {
    var id: String { day }
    var day: String
    var lb: Double
    var waist: Double? = nil
}

/// Block start and nutrition targets.
struct TrainPrefs: Codable, Equatable {
    var blockStart = "2026-12-21"
    var calories = 2350
    var protein = 185
    var buzzAfterRest = true
    var startLb = 175.0
    /// 16:8 eating window, in hours of the day.
    var windowStart = 12
    var windowEnd = 20
}

/// What to do on one set: weight (0 for bodyweight), reps and the reason.
struct SetAdvice: Equatable {
    var w: Double = 0
    var r: Int? = nil
    var bodyweight = false
    var why: String
    var up = false
    var down = false
}

enum TrainMath {
    static func fmt(_ w: Double) -> String {
        w == w.rounded() ? String(Int(w)) : String(format: "%.1f", w)
    }

    static func round(_ w: Double, step: Double) -> Double { max(step, (w / step).rounded() * step) }

    /// Estimated one-rep max (Epley).
    static func e1rm(_ s: TSet) -> Double { s.weight > 0 && s.reps > 0 ? s.weight * (1 + Double(s.reps) / 30) : 0 }

    static func setText(_ s: TSet) -> String {
        (s.weight > 0 ? fmt(s.weight) + "×" : "") + (s.r.isEmpty ? "?" : s.r) + (s.effort.map { " " + $0.label.lowercased() } ?? "")
    }

    /// The most recent logged sets of an exercise (history is newest first).
    static func last(_ name: String, in history: [TWorkout]) -> (date: String, sets: [TSet])? {
        for w in history {
            if let e = w.ex.first(where: { $0.name == name && $0.sets.contains(where: \.done) }) {
                return (w.date, e.sets.filter(\.done))
            }
        }
        return nil
    }

    /// Set 1 today, from the last time you did this exercise.
    static func base(_ e: TExercise, history: [TWorkout]) -> SetAdvice {
        let R = e.range, last = last(e.name, in: history)
        if e.bodyweight {
            if let R, R.seconds { return SetAdvice(r: R.lo, bodyweight: true, why: "Hold for \(R.lo)\(R.hi > R.lo ? "–\(R.hi)" : "") seconds. Ribs down, glutes tight.") }
            if let R, R.lo == R.hi { return SetAdvice(r: R.lo, bodyweight: true, why: "Slow and controlled. Quality over speed.") }
            let best = last?.sets.map(\.reps).max() ?? 0
            if best > 0 {
                let r = R.map { min($0.hi, best + 1) } ?? best + 1
                return SetAdvice(r: r, bodyweight: true, why: "Best set last time: \(best). Go for \(r).")
            }
            if let R { return SetAdvice(r: R.mid, bodyweight: true, why: "Aim for \(R.mid). Stop with 1–2 reps left.") }
            return SetAdvice(bodyweight: true, why: "As many clean reps as you can, stopping 1–2 short of failure.")
        }
        let inc = TrainPlan.increment(e.name)
        let ws = (last?.sets ?? []).filter { $0.weight > 0 }
        guard !ws.isEmpty, let top = ws.map(\.weight).max() else {
            let r = R?.mid
            if let w = TrainPlan.startWeight[e.name] {
                return SetAdvice(w: w, r: r, why: "Starting guess. Rate set 1 and the next set adjusts to you.")
            }
            let span = R.map { "\($0.lo)–\($0.hi) times" } ?? "cleanly"
            return SetAdvice(r: r, why: "Pick a weight you can lift \(span) with 1–2 reps left. Rate it and the next set adjusts.")
        }
        let work = ws.filter { $0.weight == top }
        let reps = work.map(\.reps)
        let short: (TSet) -> Bool = { s in s.effort == .fail || (R.map { s.reps < $0.lo } ?? false) }
        let missN = work.filter(short).count
        let miss = missN * 2 > work.count || short(work[0])
        let allTop = R.map { r in reps.allSatisfy { $0 >= r.hi } } ?? false
        let easyN = work.filter { $0.effort == .easy }.count
        let easy = easyN > 0 && easyN * 2 >= work.count
        if allTop || (easy && !miss) {
            let r = R.map { $0.lo + ($0.hi - $0.lo > 3 ? 1 : 0) }
            let why = allTop ? "You hit \(R!.hi)+ on every set last time (\(fmt(top))). Up \(fmt(inc)) lb."
                             : "\(fmt(top)) felt easy last time. Up \(fmt(inc)) lb."
            return SetAdvice(w: top + inc, r: r, why: why, up: true)
        }
        if miss {
            let w = max(inc, min(top - inc, round(top * 0.92, step: inc)))
            let at = ws.filter { $0.weight == w && $0.effort != .fail }.map(\.reps)
            var r = R?.lo
            if let R, let best = at.max() { r = min(R.hi, max(R.lo, best + 1)) }
            return SetAdvice(w: w, r: r, why: "You fell short at \(fmt(top)) last time. Drop to \(fmt(w)) and own the range.", down: true)
        }
        let avg = Int((Double(reps.reduce(0, +)) / Double(reps.count)).rounded())
        let r = R.map { min($0.hi, max($0.lo, avg + 1)) } ?? avg + 1
        return SetAdvice(w: top, r: r, why: "Same weight as last time (\(fmt(top))×\(reps.map(String.init).joined(separator: ", "))). Beat it: \(r) reps.")
    }

    /// Set j, adjusted by the last set finished today and how it felt.
    static func advice(_ e: TExercise, set j: Int, history: [TWorkout]) -> SetAdvice {
        let b = base(e, history: history)
        var p: TSet? = nil, pj = -1
        var k = min(j, e.sets.count) - 1
        while k >= 0 { if e.sets[k].done { p = e.sets[k]; pj = k; break }; k -= 1 }
        guard let p else { return b }
        let R = e.range, inc = TrainPlan.increment(e.name)
        let pw = p.weight, pr = p.reps, ef = p.effort
        let sn = "Set \(pj + 1)", fe = ef?.label.lowercased()
        if b.bodyweight {
            if pr == 0 { return b }
            if let R, R.seconds || R.lo == R.hi { return b }
            let drop = [Effort.easy: 0, .med: 1, .hard: 2, .fail: 3][ef ?? .med] ?? 1
            let r = max(1, pr - drop)
            return SetAdvice(r: r, bodyweight: true, why: "\(sn): \(pr) reps\(fe.map { ", " + $0 } ?? ""). Aim for \(r) this set.")
        }
        if pw == 0 { var x = b; x.why = "Type the weight you used on the last set and the next one adjusts."; return x }
        let tgt = b.r ?? R?.mid ?? pr
        let below = R.map { pr > 0 && pr < $0.lo } ?? false
        if ef == .fail || below || (ef == .hard && R.map { pr <= $0.lo } == true) {
            let w = max(inc, pw - inc)
            let what = ef == .fail ? "failed" : below ? "fell short" : "was a grind"
            return SetAdvice(w: w, r: R?.lo ?? pr, why: "\(sn) \(what) at \(fmt(pw)). Drop to \(fmt(w)).", down: true)
        }
        let atTop = R.map { pr >= $0.hi } ?? false
        if (ef == .easy && pr >= min(tgt, R?.hi ?? tgt)) || (atTop && ef != .hard) {
            let w = pw + inc
            let r = R.map { max($0.lo, min(pr, $0.hi) - 2) } ?? pr
            return SetAdvice(w: w, r: r, why: "\(sn) was \(ef == .easy ? "easy" : "at the top of the range"). Go up to \(fmt(w)).", up: true)
        }
        if ef == .easy { return SetAdvice(w: pw, r: tgt, why: "\(sn) felt easy. Same weight, push for \(tgt).") }
        let r = ef == .hard ? max(R?.lo ?? 1, pr - 1) : (pr > 0 ? pr : tgt)
        return SetAdvice(w: pw, r: r, why: fe.map { "\(sn) was \($0). Stay at \(fmt(pw))." } ?? "Stay at \(fmt(pw)). Rate each set so the next one adjusts.")
    }

    /// New bests in a finished workout vs everything before it (failed sets don't count).
    static func bests(in ex: [TExercise], before history: [TWorkout]) -> [String] {
        var out: [String] = []
        for e in ex {
            let bw = e.bodyweight
            let value: (TSet) -> Double = { bw ? Double($0.reps) : e1rm($0) }
            let old = history.flatMap { $0.ex.filter { $0.name == e.name } }.flatMap(\.sets).filter { $0.done && $0.effort != .fail }
            guard !old.isEmpty else { continue }
            let prev = old.map(value).max() ?? 0
            guard let best = e.sets.filter({ $0.done && $0.effort != .fail }).max(by: { value($0) < value($1) }),
                  value(best) > prev + 1e-9 else { continue }
            out.append("\(e.name) " + (bw ? "\(best.reps) reps" : "\(fmt(best.weight)) × \(best.reps)"))
        }
        return out
    }

    struct BestLift: Identifiable, Equatable {
        var id: String { name }
        var name: String
        var group: MuscleGroup
        var best: TSet
        var first: TSet
        var date: String
        var bodyweight: Bool
    }

    /// Best set per exercise (and the first one, to show progress), chest first.
    static func bestLifts(_ history: [TWorkout]) -> [BestLift] {
        var m: [String: (BestLift, Double)] = [:]
        for w in history.sorted(by: { $0.finishedAt < $1.finishedAt }) {
            for e in w.ex {
                let bw = e.bodyweight
                let value: (TSet) -> Double = { bw ? Double($0.reps) : e1rm($0) }
                guard let sb = e.sets.filter({ $0.done && $0.effort != .fail }).max(by: { value($0) < value($1) }),
                      value(sb) > 0 else { continue }
                if let cur = m[e.name] {
                    if value(sb) > cur.1 { var n = cur.0; n.best = sb; n.date = w.date; m[e.name] = (n, value(sb)) }
                } else {
                    m[e.name] = (BestLift(name: e.name, group: e.group, best: sb, first: sb, date: w.date, bodyweight: bw), value(sb))
                }
            }
        }
        let order = MuscleGroup.allCases
        return m.values.sorted {
            let a = order.firstIndex(of: $0.0.group)!, b = order.firstIndex(of: $1.0.group)!
            return a != b ? a < b : $0.1 > $1.1
        }.map(\.0)
    }

    /// Calendar helpers on yyyy-MM-dd strings (local time).
    static let dayFormat: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX"); return f }()
    static func day(_ d: Date = Date()) -> String { dayFormat.string(from: d) }
    static func date(_ s: String) -> Date { dayFormat.date(from: s) ?? Date() }
    static func days(from a: String, to b: String) -> Int {
        Calendar.current.dateComponents([.day], from: date(a), to: date(b)).day ?? 0
    }
    static func add(_ n: Int, to s: String) -> String { day(Calendar.current.date(byAdding: .day, value: n, to: date(s)) ?? Date()) }

    /// Block week (0 before the start, 1-3 during, 4+ after) and day number.
    static func block(start: String, today: String = day()) -> (week: Int, day: Int) {
        let i = days(from: start, to: today)
        return (i < 0 ? 0 : i / 7 + 1, i + 1)
    }

    /// First day of the current block week (or the calendar week, from Monday, outside the block).
    static func weekStart(start: String, today: String = day()) -> String {
        let b = block(start: start, today: today)
        if (1...3).contains(b.week) { return add((b.week - 1) * 7, to: start) }
        let wd = (Calendar.current.component(.weekday, from: date(today)) + 5) % 7   // Monday = 0
        return add(-wd, to: today)
    }

    /// Workouts finished in the current block week (or calendar week outside the block).
    static func weekCount(_ history: [TWorkout], start: String, today: String = day()) -> Int {
        let a = weekStart(start: start, today: today), z = add(7, to: a)
        return history.filter { $0.date >= a && $0.date < z }.count
    }

    /// Sets of a plan exercise in a block week: week 1 eases in with one set fewer.
    static func planSets(_ sets: Int, week: Int) -> Int { week == 1 ? max(1, sets - 1) : sets }

    /// Hard sets the four plan days add up to per muscle group in a block week.
    static func weekTargets(week: Int) -> [MuscleGroup: Int] {
        var out: [MuscleGroup: Int] = [:]
        for L in TrainPlan.order {
            for x in TrainPlan.days[L]?.exercises ?? [] { out[TrainPlan.group(of: x.name), default: 0] += planSets(x.sets, week: week) }
        }
        return out
    }

    /// Finished sets per muscle group from `from` (inclusive) on, from saved workouts plus the one in progress.
    static func setsByGroup(_ history: [TWorkout], draft: TDraft?, from: String) -> [MuscleGroup: Int] {
        var out: [MuscleGroup: Int] = [:]
        let ex = history.filter { $0.date >= from }.flatMap(\.ex) + ((draft.map { $0.date >= from } ?? false) ? draft!.ex : [])
        for e in ex { out[e.group, default: 0] += e.doneCount }
        return out
    }

    /// Weekly-average weight change and what to do about calories. The plan aims for 0.5-1 lb down a week:
    /// gaining means 150 calories less; more than 1.5 lb down after week 1 means 150 more.
    static func weightTrend(_ entries: [BodyEntry], today: String, week: Int) -> (change: Double, advice: String)? {
        guard let now = avgWeight(entries, at: today), let before = avgWeight(entries, at: add(-7, to: today)) else { return nil }
        let c = now - before, d = String(format: "%.1f", abs(c))
        if c > 0.1 { return (c, "Weekly average up \(d) lb. Cut 150 calories a day.") }
        if c < -1.5 && week > 1 { return (c, "Down \(d) lb in a week: too fast, it costs muscle. Add 150 calories a day.") }
        if c <= -0.5 { return (c, "Down \(d) lb this week: right on target (0.5–1 lb).") }
        return (c, "About flat (\(c > 0 ? "+" : "−")\(d) lb). Fine if your waist is going down; if not, cut 100 calories.")
    }

    /// 7-day average weight on a day.
    static func avgWeight(_ entries: [BodyEntry], at day: String) -> Double? {
        let v = entries.filter { $0.day <= day && days(from: $0.day, to: day) < 7 }.map(\.lb)
        return v.isEmpty ? nil : v.reduce(0, +) / Double(v.count)
    }
}

/// How hard to train today from last night's recovery, sleep and resting heart rate.
struct Readiness: Equatable {
    enum Level: String { case green, yellow, red, unknown }
    var level: Level
    var recovery: Double?
    var sleepHours: Double?
    var headline: String
    var advice: String

    static func from(recovery: Double?, asleepMin: Double?, rhr: Double?, usualRHR: Double?, hrv: Double?, usualHRV: Double?,
                     hoursSinceWake: Double?) -> Readiness {
        let sleepH = asleepMin.map { $0 / 60 }
        guard let rec = recovery, (hoursSinceWake ?? 0) < 20 else {
            return Readiness(level: .unknown, recovery: nil, sleepHours: sleepH, headline: "No recovery for today yet",
                             advice: "Wear the band tonight with the app connected. The plan runs as written.")
        }
        var notes: [String] = []
        if let s = sleepH, s < 6 { notes.append(String(format: "only %.1f h of sleep", s)) }
        if let r = rhr, let u = usualRHR, r - u >= 4 { notes.append(String(format: "resting HR %.0f above usual", r - u)) }
        if let h = hrv, let u = usualHRV, u > 0, h < u * 0.8 { notes.append("HRV well below usual") }
        let why = notes.isEmpty ? "" : " (" + notes.joined(separator: ", ") + ")"
        if rec >= 67 && notes.isEmpty {
            return Readiness(level: .green, recovery: rec, sleepHours: sleepH, headline: "Green: push it today",
                             advice: "Take the last set of each chest exercise to Hard.")
        }
        if rec < 34 || notes.count >= 2 {
            return Readiness(level: .red, recovery: rec, sleepHours: sleepH, headline: "Red: lighter day\(why)",
                             advice: "One set fewer on each exercise and nothing to failure. Keep the weights, cut the volume.")
        }
        return Readiness(level: .yellow, recovery: rec, sleepHours: sleepH, headline: "Yellow: train as planned\(why)",
                         advice: "Stop presses at Medium (1–2 reps left). Isolation work can go to Hard.")
    }
}

/// Heart-rate summary of a workout from per-second samples.
enum TrainHR {
    /// Per-minute averages from (unix s, bpm) samples.
    static func minutes(_ s: [(t: Int, hr: Int)]) -> [Double] {
        var buckets: [Int: (Int, Int)] = [:]
        for x in s { let m = x.t / 60; let b = buckets[m] ?? (0, 0); buckets[m] = (b.0 + x.hr, b.1 + 1) }
        return buckets.keys.sorted().map { Double(buckets[$0]!.0) / Double(buckets[$0]!.1) }
    }

    /// The app's day-strain formula applied to just this workout (0-21).
    static func strain(minutes: [Double]) -> Double? {
        guard !minutes.isEmpty else { return nil }
        let load = minutes.filter { $0 >= 94 }.reduce(0) { $0 + exp(0.065 * ($1 - 100)) }
        return min(21, 0.78115 * pow(load, 0.40855))
    }

    /// Active calories from heart rate (Keytel et al. 2005), never below resting burn for the same time.
    static func calories(avgHR: Double, minutes: Double, kg: Double, age: Double, male: Bool, bmr: Double) -> Double {
        let perMin = male ? (-55.0969 + 0.6309 * avgHR + 0.1988 * kg + 0.2017 * age) / 4.184
                          : (-20.4022 + 0.4472 * avgHR - 0.1263 * kg + 0.074 * age) / 4.184
        return max(bmr / 1440 * minutes, perMin * minutes)
    }

    /// Minutes in heart-rate zones 0-5 from per-second samples.
    static func zoneMinutes(_ s: [(t: Int, hr: Int)], zone: (Double) -> Int) -> [Double] {
        var z = [Double](repeating: 0, count: 6)
        for x in s { z[max(0, min(5, zone(Double(x.hr))))] += 1.0 / 60 }
        return z
    }

    /// Heart rate every 10 s (mean of each 10-s slot), for a compact chart.
    static func series(_ s: [(t: Int, hr: Int)]) -> [Int] {
        guard let t0 = s.first?.t else { return [] }
        var slots: [Int: (Int, Int)] = [:]
        for x in s { let k = (x.t - t0) / 10; let b = slots[k] ?? (0, 0); slots[k] = (b.0 + x.hr, b.1 + 1) }
        guard let last = slots.keys.max() else { return [] }
        var out: [Int] = [], prev = s[0].hr
        for k in 0...last {
            if let b = slots[k] { prev = Int((Double(b.0) / Double(b.1)).rounded()) }
            out.append(prev)
        }
        return out
    }
}
