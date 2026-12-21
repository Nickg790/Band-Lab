// Checks for the Train tab's Foundation-only logic (suggestions, targets, readiness, heart-rate maths, drawings).
// Run from the repo root with any Swift 5.9+ toolchain, e.g.:
//   swiftc -swift-version 5 -o /tmp/train_tests ios/BandLab/Training/TrainPlan.swift ios/BandLab/Training/TrainEngine.swift \
//     ios/BandLab/Training/TrainDrawing.swift ios/BandLab/Training/TrainDrawingData.swift tests/train/main.swift && /tmp/train_tests

import Foundation
var fails = 0
func check(_ c: Bool, _ m: String) { if !c { fails += 1; print("FAIL", m) } else { print("ok  ", m) } }
func ex(_ n: String, _ s: Int = 3) -> TExercise { let d = TrainPlan.lookup(n)!; return TExercise(name: n, sets: s, reps: d.ex.reps, note: d.ex.note, group: d.group) }

// groups
check(TrainPlan.group(of: "Leg curl") == .legs, "leg curl is legs")
check(TrainPlan.group(of: "EZ bar curl") == .biceps, "custom curl is biceps")
check(TrainPlan.group(of: "Cable lat pulldown wide") == .back, "custom pulldown back")
check(TrainPlan.group(of: "Hip abduction thing") == .chest, "unknown -> chest")
check(TrainPlan.isBodyweight("Feet-elevated push-ups") && !TrainPlan.isBodyweight("Rope pushdown"), "bodyweight detection")
check(RepRange("6-10") == RepRange("6-10") && RepRange("6-10")!.lo == 6 && RepRange("6-10")!.hi == 10, "range 6-10")
check(RepRange("8/side")!.lo == 8 && RepRange("8/side")!.hi == 8, "range 8/side")
check(RepRange("30-45 s")!.seconds && !RepRange("10-15")!.seconds, "range seconds")
check(RepRange("max") == nil, "range max")
check(TrainPlan.increment("Chest press machine") == 10 && TrainPlan.increment("Dumbbell curl") == 5 && TrainPlan.increment("Single-arm cable pulldown") == 5, "increments")

// fresh: starting guess
var fp = ex("Dumbbell floor press", 2)
var a = TrainMath.base(fp, history: [])
check(a.w == 50 && a.r == 8, "start guess 50 x 8: \(a)")
// set 1 easy at 50x8 -> set 2 up to 55
fp.sets[0] = TSet(w: "50", r: "8", done: true, effort: .easy)
a = TrainMath.advice(fp, set: 1, history: [])
check(a.w == 55 && a.r == 6 && a.up, "set2 up: \(a)")
// fail -> drop
fp.sets[0] = TSet(w: "55", r: "5", done: true, effort: .fail)
a = TrainMath.advice(fp, set: 1, history: [])
check(a.w == 50 && a.down, "fail drop: \(a)")
// medium -> stay same reps
fp.sets[0] = TSet(w: "50", r: "8", done: true, effort: .med)
a = TrainMath.advice(fp, set: 1, history: [])
check(a.w == 50 && a.r == 8 && !a.up && !a.down, "medium stays: \(a)")
// hard at low end -> drop
fp.sets[0] = TSet(w: "50", r: "6", done: true, effort: .hard)
a = TrainMath.advice(fp, set: 1, history: [])
check(a.w == 45 && a.down, "hard at bottom drops: \(a)")

// history-based progression
func wk(_ e: TExercise, _ sets: [TSet], _ d: String) -> TWorkout { var x = e; x.sets = sets; return TWorkout(id: d, date: d, day: "A", title: "t", ex: [x], sets: sets.count, startedAt: TrainMath.date(d), finishedAt: TrainMath.date(d).addingTimeInterval(3600)) }
let fresh = ex("Dumbbell floor press", 2)
var h = [wk(fresh, [TSet(w: "50", r: "10", done: true, effort: .med), TSet(w: "50", r: "10", done: true, effort: .hard)], "2026-12-21")]
a = TrainMath.base(fresh, history: h)
check(a.w == 55 && a.up, "all top -> up: \(a)")
h = [wk(fresh, [TSet(w: "50", r: "8", done: true, effort: .easy), TSet(w: "55", r: "5", done: true, effort: .fail)], "2026-12-21")]
a = TrainMath.base(fresh, history: h)
check(a.w == 50 && a.r == 9 && a.down, "missed at 55 -> 50 x 9: \(a)")
h = [wk(fresh, [TSet(w: "50", r: "8", done: true, effort: .med), TSet(w: "50", r: "7", done: true, effort: .hard)], "2026-12-21")]
a = TrainMath.base(fresh, history: h)
check(a.w == 50 && a.r == 9, "same weight beat it: \(a)")
h = [wk(fresh, [TSet(w: "50", r: "8", done: true, effort: .easy), TSet(w: "50", r: "8", done: true, effort: .easy)], "2026-12-21")]
check(TrainMath.base(fresh, history: h).w == 55, "mostly easy -> up")

// bodyweight
var pu = ex("Feet-elevated push-ups", 2)
check(TrainMath.base(pu, history: []).bodyweight && TrainMath.base(pu, history: []).r == nil, "bw max no target")
pu.sets[0] = TSet(w: "", r: "20", done: true, effort: .hard)
check(TrainMath.advice(pu, set: 1, history: []).r == 18, "bw hard -> 18")
let db = ex("Dead bug", 3)
check(TrainMath.base(db, history: []).r == 8, "dead bug 8")
let pl = ex("Plank", 3)
check(TrainMath.base(pl, history: []).r == 30, "plank 30 s")

// bests
let prev = [wk(fresh, [TSet(w: "50", r: "8", done: true, effort: .med)], "2026-12-21")]
var now = fresh; now.sets = [TSet(w: "55", r: "8", done: true, effort: .med), TSet(w: "60", r: "3", done: true, effort: .fail)]
let b = TrainMath.bests(in: [now], before: prev)
check(b == ["Dumbbell floor press 55 × 8"], "bests ignore failed: \(b)")
check(TrainMath.bests(in: [now], before: []).isEmpty, "first time is not a best")
let bl = TrainMath.bestLifts(prev + [wk(fresh, now.sets, "2026-12-24")])
check(bl.count == 1 && bl[0].best.w == "55" && bl[0].first.w == "50", "best lifts: \(bl.map { ($0.name, $0.best.w, $0.first.w) })")

// block & week
check(TrainMath.block(start: "2026-12-21", today: "2026-12-21") == (1, 1), "block day 1")
check(TrainMath.block(start: "2026-12-21", today: "2026-12-28").week == 2, "block week 2")
check(TrainMath.block(start: "2026-12-21", today: "2026-12-20").week == 0, "before block")
check(TrainMath.weekCount(h, start: "2026-12-21", today: "2026-12-23") == 1, "week count")

// readiness
check(Readiness.from(recovery: 80, asleepMin: 450, rhr: 55, usualRHR: 55, hrv: 90, usualHRV: 90, hoursSinceWake: 3).level == .green, "green")
check(Readiness.from(recovery: 50, asleepMin: 330, rhr: 55, usualRHR: 55, hrv: 90, usualHRV: 90, hoursSinceWake: 3).level == .yellow, "yellow short sleep")
check(Readiness.from(recovery: 50, asleepMin: 330, rhr: 61, usualRHR: 55, hrv: 90, usualHRV: 90, hoursSinceWake: 3).level == .red, "red two flags")
check(Readiness.from(recovery: 20, asleepMin: 450, rhr: nil, usualRHR: nil, hrv: nil, usualHRV: nil, hoursSinceWake: 3).level == .red, "red low rec")
check(Readiness.from(recovery: 80, asleepMin: 450, rhr: nil, usualRHR: nil, hrv: nil, usualHRV: nil, hoursSinceWake: 30).level == .unknown, "stale -> unknown")

// HR
let samples = (0..<600).map { (t: 1_000_000 + $0, hr: $0 < 300 ? 100 : 140) }
let mins = TrainHR.minutes(samples)
check(mins.count == 10 || mins.count == 11, "minutes \(mins.count)")
let st = TrainHR.strain(minutes: mins)!
check(st > 0 && st < 21, "strain \(st)")
check(TrainHR.series(samples).count == 60, "series \(TrainHR.series(samples).count)")
check(TrainMath.avgWeight([BodyEntry(day: "2026-12-20", lb: 175), BodyEntry(day: "2026-12-22", lb: 173)], at: "2026-12-22") == 174, "avg weight")

// codable round trip
let d = TDraft(date: "2026-12-21", day: "A", title: "Day A", ex: [now])
let back = try! JSONDecoder().decode(TDraft.self, from: JSONEncoder().encode(d))
check(back == d, "draft codable")

// --- weekly targets, sets by group, calories, zones, drawings
let t1 = TrainMath.weekTargets(week: 1), t2 = TrainMath.weekTargets(week: 2)
check(t2[.chest] == 20 && t1[.chest] == 12, "chest targets \(t1[.chest] ?? 0)/\(t2[.chest] ?? 0)")
check(t2[.biceps] == 10 && t2[.abs] == 12 && t2[.back] == 6 && t2[.shoulders] == 4 && t2[.triceps] == 4, "other targets \(t2)")
check(TrainMath.weekStart(start: "2026-12-21", today: "2026-12-30") == "2026-12-28", "week start in block")
check(TrainMath.weekStart(start: "2026-12-21", today: "2027-01-14") == "2027-01-11", "week start after block (Monday)")
var hx = TExercise(name: "Dumbbell floor press", sets: 3, reps: "6-10"); hx.sets[0].done = true; hx.sets[1].done = true
let hw = TWorkout(id: "1", date: "2026-12-22", day: "A", title: "A", ex: [hx], sets: 2, startedAt: Date(), finishedAt: Date())
var dx = TExercise(name: "Dumbbell curl", sets: 2, reps: "10-12"); dx.sets[0].done = true
let dd = TDraft(date: "2026-12-23", day: "B", title: "B", ex: [dx])
let sg = TrainMath.setsByGroup([hw], draft: dd, from: "2026-12-21")
check(sg[.chest] == 2 && sg[.biceps] == 1, "sets by group \(sg)")
check(TrainMath.setsByGroup([hw], draft: dd, from: "2026-12-28").isEmpty, "sets by group window")
let kc = TrainHR.calories(avgHR: 120, minutes: 45, kg: 79.4, age: 24, male: true, bmr: 1800)
check(kc > 300 && kc < 500, "keytel 45 min @120 = \(Int(kc))")
check(TrainHR.calories(avgHR: 60, minutes: 45, kg: 79.4, age: 24, male: true, bmr: 1800) >= 1800.0 / 1440 * 45, "calorie floor")
let zs = TrainHR.zoneMinutes((0..<120).map { (t: $0, hr: $0 < 60 ? 100 : 160) }, zone: { $0 > 150 ? 4 : 1 })
check(abs(zs[1] - 1) < 1e-9 && abs(zs[4] - 1) < 1e-9, "zone minutes")
var missing: [String] = []
for n in TrainPlan.allNames where TrainDrawing.pose(for: n) == nil { missing.append(n) }
check(missing.isEmpty, "every library exercise has a drawing \(missing)")
check(TrainDrawing.key(for: "Incline dumbbell press") == "incline" && TrainDrawing.key(for: "Hammer curl thing") == "curl", "drawing keywords")
check(TrainDrawing.key(for: "zzz") == nil, "no drawing")
var bad: [String] = []
for (k, p) in TrainDrawing.poses {
    for s in TrainDrawing.segments(p.start) + TrainDrawing.segments(p.end) where s.points.isEmpty || !"htTaldcb".contains(s.kind) { bad.append(k + String(s.kind)) }
    for s in TrainDrawing.segments(p.props) where !"FCPRB".contains(s.kind) { bad.append(k + String(s.kind)) }
    if !p.arrow.isEmpty && TrainDrawing.points(p.arrow).count != 2 { bad.append(k + " arrow") }
}
check(bad.isEmpty, "drawings parse \(bad)")
var tr = TExercise(name: "Cable crunch", sets: 3, reps: "10-15"); tr.trimmed = true
let tb = try! JSONDecoder().decode(TExercise.self, from: JSONEncoder().encode(tr))
check(tb.trimmed == true, "trimmed codable")
let old = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"Plank","group":"abs","reps":"30-45 s","note":"","extra":false,"sets":[]}"#
check((try? JSONDecoder().decode(TExercise.self, from: Data(old.utf8)))?.trimmed == nil, "old exercise json decodes")

let we1 = (0..<14).map { BodyEntry(day: TrainMath.add($0, to: "2026-12-21"), lb: 175 - Double($0) * 0.1) }
let wt1 = TrainMath.weightTrend(we1, today: "2027-01-03", week: 2)
check(wt1 != nil && abs(wt1!.change + 0.7) < 1e-6 && wt1!.advice.contains("on target"), "trend on target \(String(describing: wt1))")
let we2 = (0..<14).map { BodyEntry(day: TrainMath.add($0, to: "2026-12-21"), lb: 175 + Double($0) * 0.1) }
check(TrainMath.weightTrend(we2, today: "2027-01-03", week: 2)?.advice.contains("Cut 150") == true, "trend gaining")
let we3 = (0..<14).map { BodyEntry(day: TrainMath.add($0, to: "2026-12-21"), lb: 175 - Double($0) * 0.4) }
check(TrainMath.weightTrend(we3, today: "2027-01-03", week: 2)?.advice.contains("Add 150") == true, "trend too fast")
check(TrainMath.weightTrend(Array(we1.suffix(3)), today: "2027-01-03", week: 2) == nil, "trend needs two weeks")
print(fails == 0 ? "ALL PASSED" : "\(fails) FAILED")
exit(fails == 0 ? 0 : 1)
