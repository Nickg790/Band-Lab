import SwiftUI
import UIKit

/// Food logged for one day, for the plan's calorie / protein targets. Carbs and fat are tracked too.
struct FoodDay: Codable, Equatable {
    var kcal = 0
    var protein = 0
    var carbs = 0
    var fat = 0

    init(kcal: Int = 0, protein: Int = 0, carbs: Int = 0, fat: Int = 0) {
        self.kcal = kcal; self.protein = protein; self.carbs = carbs; self.fat = fat
    }

    // Tolerate older saved days that stored only kcal and protein.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kcal = (try? c.decode(Int.self, forKey: .kcal)) ?? 0
        protein = (try? c.decode(Int.self, forKey: .protein)) ?? 0
        carbs = (try? c.decode(Int.self, forKey: .carbs)) ?? 0
        fat = (try? c.decode(Int.self, forKey: .fat)) ?? 0
    }
}

/// One logged food — from a description, a frequent tap, or typed numbers. Kept so the app can learn
/// the foods you eat most and offer them as one-tap adds.
struct FoodItem: Codable, Equatable, Identifiable {
    var id = UUID().uuidString
    var day: String
    var name: String
    var kcal: Int
    var protein: Int
    var carbs: Int
    var fat: Int
    var at: Date = Date()
}

/// One-second clock for the Train tab's timers, kept apart from TrainCoach so only the timers redraw each second.
final class TrainClock: ObservableObject {
    static let shared = TrainClock()
    @Published var now = Date()
}

/// The Train tab's state: the workout in progress, finished workouts, weigh-ins and food, the rest timer, and the band
/// hookup (heart rate per set, a buzz when rest is over, the workout's strain, zones and calories).
/// Everything is saved in the app's database (table `train`) as you go. Main thread only.
final class TrainCoach: ObservableObject {
    static let shared = TrainCoach()

    @Published private(set) var draft: TDraft?
    @Published private(set) var history: [TWorkout] = []          // newest first
    @Published private(set) var weighIns: [BodyEntry] = []        // oldest first
    @Published private(set) var food: [String: FoodDay] = [:]
    @Published private(set) var foodLog: [FoodItem] = []          // every logged item, oldest first
    @Published var prefs = TrainPrefs() { didSet { if prefs != oldValue { save(prefs, kind: "prefs", key: "prefs") } } }

    /// The expanded exercise card.
    @Published var open: UUID?
    /// Rest timer: when it ends, how long it was, and what it follows.
    @Published private(set) var restEnd: Date?
    @Published private(set) var restLength = 0
    @Published private(set) var restAfter = ""
    /// Heart rate when the current rest started (the set's peak), to show how far it has come down.
    @Published private(set) var restPeak: Int?
    /// The workout just finished (shows the summary sheet).
    @Published var summary: TWorkout?
    /// The clock the timers on screen read (TrainClock ticks every second during a workout).
    var now: Date { TrainClock.shared.now }

    private var ticker: Timer?
    private var dropTried: Set<String> = []
    private var liveOn = false

    private init() {
        prefs = Self.load(TrainPrefs.self, kind: "prefs").first.map { $0.1 } ?? TrainPrefs()
        history = Self.load(TWorkout.self, kind: "workout").map { $0.1 }.sorted { $0.finishedAt > $1.finishedAt }
        weighIns = Self.load(BodyEntry.self, kind: "body").map { $0.1 }.sorted { $0.day < $1.day }
        food = Dictionary(Self.load(FoodDay.self, kind: "food"), uniquingKeysWith: { a, _ in a })
        foodLog = Self.load(FoodItem.self, kind: "foodlog").map { $0.1 }.sorted { $0.at < $1.at }
        if let d = Self.load(TDraft.self, kind: "draft").first.map({ $0.1 }) {
            // A plan from an earlier day that was never started is replaced by today's.
            if d.date == TrainMath.day() || d.startedAt != nil { draft = d }
        }
        if draft?.startedAt != nil { startTicker() }
    }

    // MARK: - Reading the plan

    var today: String { TrainMath.day() }
    var block: (week: Int, day: Int) { TrainMath.block(start: prefs.blockStart, today: today) }
    var weekDone: Int { TrainMath.weekCount(history, start: prefs.blockStart, today: today) }
    var finishedToday: TWorkout? { history.first { $0.date == today } }
    var started: Bool { draft?.startedAt != nil }
    var doneSets: Int { draft?.ex.reduce(0) { $0 + $1.doneCount } ?? 0 }
    var totalSets: Int { draft?.ex.reduce(0) { $0 + $1.sets.count } ?? 0 }

    /// Next plan day in the A → B → C → D rotation.
    var nextDay: String {
        guard let last = history.first?.day, let i = TrainPlan.order.firstIndex(of: last) else { return "A" }
        return TrainPlan.order[(i + 1) % TrainPlan.order.count]
    }

    /// Today's readiness from last night (recovery, sleep, resting HR and HRV vs the two weeks before).
    var readiness: Readiness {
        let ns = Engine.shared.nights.filter { $0.isNap != true }
        guard let n = ns.last else {
            return Readiness.from(recovery: nil, asleepMin: nil, rhr: nil, usualRHR: nil, hrv: nil, usualHRV: nil, hoursSinceWake: nil)
        }
        let prev = Array(ns.dropLast().suffix(14))
        return Readiness.from(recovery: n.recovery, asleepMin: n.asleepMin, rhr: n.rhr, usualRHR: Self.median(prev.compactMap(\.rhr)),
                              hrv: n.hrv, usualHRV: Self.median(prev.compactMap(\.hrv)),
                              hoursSinceWake: Date().timeIntervalSince1970 / 3600 - Double(n.wake) / 3600)
    }

    var lastNight: Night? { Engine.shared.nights.last { $0.isNap != true } }

    /// Usual resting HR and HRV (median of the 14 nights before last night).
    var usual: (rhr: Double?, hrv: Double?) {
        let prev = Array(Engine.shared.nights.filter { $0.isNap != true }.dropLast().suffix(14))
        return (Self.median(prev.compactMap(\.rhr)), Self.median(prev.compactMap(\.hrv)))
    }

    static func median(_ v: [Double]) -> Double? {
        guard !v.isEmpty else { return nil }
        let s = v.sorted(), m = s.count / 2
        return s.count % 2 == 0 ? (s[m - 1] + s[m]) / 2 : s[m]
    }

    /// A nudge to rest instead (four done this week, or two days in a row).
    var restHint: String? {
        if weekDone >= 4 { return "All 4 workouts are done this week. Rest, walk 8–10k steps and hit your protein." }
        let y = TrainMath.add(-1, to: today), yy = TrainMath.add(-2, to: today)
        if history.contains(where: { $0.date == y }) && history.contains(where: { $0.date == yy }) {
            return "Two days in a row behind you: today is a good rest day. The plan waits for you."
        }
        return nil
    }

    /// Body weight (lb) to use for calories: the latest weigh-in, else the block's starting weight.
    var currentLb: Double { weighIns.last?.lb ?? prefs.startLb }

    // MARK: - Making a workout

    /// Today's workout, created when the tab opens (unless one is already finished today).
    func ensureDraft() {
        TrainClock.shared.now = Date()
        if draft == nil && finishedToday == nil { setDraft(makeDraft(day: nextDay)) }
    }

    func makeDraft(day L: String) -> TDraft {
        let wk = block.week
        let p = TrainPlan.days[L] ?? TrainPlan.days["A"]!
        var d = TDraft(date: today, day: L, title: "Day \(L) · \(p.title)",
                       ex: p.exercises.map { TExercise(name: $0.name, sets: TrainMath.planSets($0.sets, week: wk), reps: $0.reps, note: $0.note) })
        var why: [String] = []
        if L == nextDay { why.append(history.isEmpty ? "First workout of the plan." : "Next in the rotation after Day \(history[0].day).") }
        if wk == 1 { why.append("Week 1 eases in: one set fewer on each exercise.") }
        if wk == 3 { why.append("Last week of the block: push every last set to Hard.") }
        if readiness.level == .red {
            trim(&d)
            why.append("Red recovery: one set taken off each exercise.")
        }
        d.why = why.joined(separator: " ")
        return d
    }

    /// Switch to another plan day (drops what's on screen).
    func pick(day L: String) {
        open = nil
        setDraft(makeDraft(day: L))
    }

    /// Start a second workout after one is already done today.
    func startAnother() { setDraft(makeDraft(day: nextDay)) }

    private func trim(_ d: inout TDraft) {
        for i in d.ex.indices where d.ex[i].sets.count > 1 && !d.ex[i].sets.last!.done {
            d.ex[i].sets.removeLast()
            d.ex[i].trimmed = true
        }
        d.lighter = true
    }

    /// Lighter day on/off (red recovery): one set fewer on each exercise, or put them back.
    func setLighter(_ on: Bool) {
        guard var d = draft, d.lighter != on else { return }
        if on { trim(&d) } else {
            for i in d.ex.indices where d.ex[i].trimmed == true {
                d.ex[i].sets.append(TSet())
                d.ex[i].trimmed = nil
            }
            d.lighter = false
        }
        setDraft(d)
    }

    // MARK: - Editing exercises

    private func index(_ id: UUID) -> Int? { draft?.ex.firstIndex { $0.id == id } }

    func swap(_ id: UUID, to name: String) {
        guard var d = draft, let i = index(id) else { return }
        let old = d.ex[i]
        let lib = TrainPlan.lookup(name)
        var e = TExercise(name: lib?.ex.name ?? name, sets: old.sets.count, reps: lib?.ex.reps ?? old.reps,
                          note: lib?.ex.note ?? "Swapped in for \(old.name).", extra: old.extra)
        e.id = old.id
        e.trimmed = old.trimmed
        d.ex[i] = e
        setDraft(d)
    }

    func remove(_ id: UUID) {
        guard var d = draft, let i = index(id) else { return }
        d.ex.remove(at: i)
        if open == id { open = nil }
        setDraft(d)
    }

    func add(name: String) {
        guard var d = draft else { return }
        let lib = TrainPlan.lookup(name)
        let e = TExercise(name: lib?.ex.name ?? name, sets: 2, reps: lib?.ex.reps ?? "10-15", note: lib?.ex.note ?? "", extra: true)
        d.ex.append(e)
        setDraft(d)
        open = e.id
    }

    func move(_ id: UUID, by step: Int) {
        guard var d = draft, let i = index(id), d.ex.indices.contains(i + step) else { return }
        d.ex.swapAt(i, i + step)
        setDraft(d)
    }

    func addSet(_ id: UUID) {
        guard var d = draft, let i = index(id), d.ex[i].sets.count < 10 else { return }
        d.ex[i].sets.append(TSet())
        setDraft(d)
    }

    func removeSet(_ id: UUID) {
        guard var d = draft, let i = index(id), d.ex[i].sets.count > 1, let j = d.ex[i].sets.lastIndex(where: { !$0.done }) else { return }
        d.ex[i].sets.remove(at: j)
        setDraft(d)
    }

    /// Text binding for a set's weight or reps.
    func field(_ id: UUID, _ j: Int, reps: Bool) -> Binding<String> {
        Binding(get: { [weak self] in
            guard let self, let i = self.index(id), let d = self.draft, d.ex[i].sets.indices.contains(j) else { return "" }
            return reps ? d.ex[i].sets[j].r : d.ex[i].sets[j].w
        }, set: { [weak self] v in
            guard let self, var d = self.draft, let i = self.index(id), d.ex[i].sets.indices.contains(j) else { return }
            let clean = String(v.filter { $0.isNumber || $0 == "." || $0 == "," }.prefix(5))
            if reps { d.ex[i].sets[j].r = clean } else { d.ex[i].sets[j].w = clean }
            self.setDraft(d)
        })
    }

    func advice(_ e: TExercise, _ j: Int) -> SetAdvice { TrainMath.advice(e, set: j, history: history) }

    /// The first set not yet done in an exercise.
    func currentSet(_ e: TExercise) -> Int? { e.sets.firstIndex { !$0.done } }

    // MARK: - Doing sets

    /// Rate a set: marks it done too (filling in the suggestion where nothing was typed) and starts the rest timer.
    func rate(_ id: UUID, _ j: Int, _ effort: Effort) {
        guard var d = draft, let i = index(id), d.ex[i].sets.indices.contains(j) else { return }
        d.ex[i].sets[j].effort = effort
        setDraft(d)
        if !d.ex[i].sets[j].done { complete(id, j) }
    }

    /// Check a set off (or un-check it).
    func toggle(_ id: UUID, _ j: Int) {
        guard var d = draft, let i = index(id), d.ex[i].sets.indices.contains(j) else { return }
        if d.ex[i].sets[j].done {
            d.ex[i].sets[j].done = false
            d.ex[i].sets[j].doneAt = nil
            setDraft(d)
            if restAfter.hasPrefix("\(d.ex[i].name) set \(j + 1)") { skipRest() }
        } else {
            complete(id, j)
        }
    }

    private func complete(_ id: UUID, _ j: Int) {
        guard var d = draft, let i = index(id) else { return }
        let a = advice(d.ex[i], j)
        var s = d.ex[i].sets[j]
        if s.w.isEmpty && !a.bodyweight && a.w > 0 { s.w = TrainMath.fmt(a.w) }
        if s.r.isEmpty, let r = a.r { s.r = String(r) }
        let at = Date()
        s.done = true
        s.doneAt = at
        s.peakHR = peakHR(before: at)
        d.ex[i].sets[j] = s
        if d.startedAt == nil { d.startedAt = at.addingTimeInterval(-120) }
        setDraft(d)
        startTicker()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()

        let left = d.ex.flatMap(\.sets).contains { !$0.done }
        if left { startRest(TrainPlan.restSeconds(d.ex[i].name), after: "\(d.ex[i].name) set \(j + 1)", peak: s.peakHR) }
        if d.ex[i].allDone {
            // On to the next exercise that isn't finished.
            let next = d.ex[(i + 1)...].first(where: { !$0.allDone }) ?? d.ex.first(where: { !$0.allDone })
            withAnimation(.snappy) { open = next?.id }
        }
    }

    /// Highest heart rate in the 90 s before a set was checked off.
    private func peakHR(before t: Date) -> Int? {
        let to = Int(t.timeIntervalSince1970)
        let v = Store.shared.liveHR(from: to - 90, to: to).map(\.hr).max()
        return v ?? BandLink.shared.liveHR
    }

    // MARK: - Rest timer

    func startRest(_ seconds: Int, after: String, peak: Int?) {
        restLength = seconds
        restEnd = Date().addingTimeInterval(TimeInterval(seconds))
        restAfter = after
        restPeak = peak
        TrainClock.shared.now = Date()
    }

    func addRest(_ seconds: Int) {
        guard let e = restEnd else { return }
        restEnd = e.addingTimeInterval(TimeInterval(seconds))
        restLength += seconds
    }

    func skipRest() {
        restEnd = nil
        Notifier.cancel(["train.rest"])
    }

    var restLeft: Int? { restEnd.map { max(0, Int($0.timeIntervalSince(now).rounded(.up))) } }

    /// The heart rate that counts as "recovered" between sets: halfway between resting and maximum.
    var recoveredHR: Int {
        let r = HeartZones.range()
        return Int((r.rest + 0.5 * (r.max - r.rest)).rounded())
    }

    /// Called when the app goes to the background or comes back: the phone's notification covers the end of rest
    /// while the screen is off.
    func scene(active: Bool) {
        if active { Notifier.cancel(["train.rest"]); TrainClock.shared.now = Date(); return }
        if let e = restEnd, e > Date() {
            Notifier.schedule(id: "train.rest", title: "Rest is over", body: "Next set: \(nextSetText ?? "back to it").", at: e)
        }
    }

    /// "Floor press · set 2: 55 × 8" for the next set to do.
    var nextSetText: String? {
        guard let d = draft else { return nil }
        let order = open.flatMap { id in d.ex.firstIndex { $0.id == id } }.map { Array(d.ex[$0...]) + Array(d.ex[..<$0]) } ?? d.ex
        guard let e = order.first(where: { !$0.allDone }), let j = currentSet(e) else { return nil }
        let a = advice(e, j)
        let what = a.bodyweight ? (a.r.map { "\($0)\(e.range?.seconds == true ? " s" : " reps")" } ?? "max reps")
                                : (a.w > 0 ? TrainMath.fmt(a.w) : "?") + (a.r.map { " × \($0)" } ?? "")
        return "\(e.name) · set \(j + 1): \(what)"
    }

    // MARK: - Ticker (rest end, heart-rate drop after each set, keeping live heart rate on)

    private func startTicker() {
        guard ticker == nil else { return }
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        ticker = t
        BandLink.shared.setLive(true)
        liveOn = true
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
        if liveOn { BandLink.shared.setLive(false); liveOn = false }
    }

    private func tick() {
        TrainClock.shared.now = Date()
        let second = Int(now.timeIntervalSince1970)
        // Re-assert the band's live mode now and then: another screen may switch it off as it closes.
        if second % 15 == 0 { BandLink.shared.setLive(true) }
        if let e = restEnd, now >= e {
            restEnd = nil
            // Only right on time: coming back to the app long after the end shouldn't set the band off.
            if now.timeIntervalSince(e) < 10 {
                if prefs.buzzAfterRest { BandLink.shared.buzz(effects: BandAlerts.zoneHigh) }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
        }
        measureDrops()
        // A workout left open for 3 hours is over: stop listening.
        if let s = draft?.startedAt, now.timeIntervalSince(s) > 3 * 3600, restEnd == nil { stopTicker() }
    }

    /// Heart-rate drop one minute after each set (peak minus the average 55-65 s later).
    private func measureDrops() {
        guard var d = draft else { return }
        var changed = false
        for i in d.ex.indices {
            for j in d.ex[i].sets.indices {
                let s = d.ex[i].sets[j]
                guard s.done, s.drop60 == nil, let peak = s.peakHR, let at = s.doneAt else { continue }
                let age = now.timeIntervalSince(at)
                let key = "\(d.ex[i].id)-\(j)-\(Int(at.timeIntervalSince1970))"
                guard age >= 66, age < 600, !dropTried.contains(key) else { continue }
                dropTried.insert(key)
                let t = Int(at.timeIntervalSince1970)
                let v = Store.shared.liveHR(from: t + 55, to: t + 65).map(\.hr)
                guard !v.isEmpty else { continue }
                let mean = Double(v.reduce(0, +)) / Double(v.count)
                d.ex[i].sets[j].drop60 = max(0, Int((Double(peak) - mean).rounded()))
                changed = true
            }
        }
        if changed { setDraft(d) }
    }

    // MARK: - Finishing

    func finish() {
        guard let d = draft, d.ex.contains(where: { $0.doneCount > 0 }) else { return }
        let end = Date()
        let firstDone = d.ex.flatMap(\.sets).compactMap(\.doneAt).min()
        let start = min(d.startedAt ?? end.addingTimeInterval(-1800), firstDone?.addingTimeInterval(-120) ?? end)
        var ex = d.ex.filter { $0.doneCount > 0 }
        for i in ex.indices { ex[i].sets = ex[i].sets.filter(\.done) }
        var w = TWorkout(id: Self.idFormat.string(from: end), date: d.date, day: d.day, title: d.title, ex: ex,
                         sets: ex.reduce(0) { $0 + $1.sets.count }, startedAt: start, finishedAt: end)
        let samples = Store.shared.liveHR(from: Int(start.timeIntervalSince1970), to: Int(end.timeIntervalSince1970))
            .map { (t: $0.unix, hr: $0.hr) }
        if samples.count >= 60 {
            let hrs = samples.map { Double($0.hr) }
            let avg = hrs.reduce(0, +) / Double(hrs.count)
            let p = Profile.current
            w.avgHR = avg
            w.maxHR = hrs.max()
            w.zoneMinutes = TrainHR.zoneMinutes(samples) { HeartZones.zone($0) }
            w.strain = TrainHR.strain(minutes: TrainHR.minutes(samples))
            w.calories = TrainHR.calories(avgHR: avg, minutes: w.minutes, kg: currentLb / 2.20462, age: p.age, male: p.isMale, bmr: p.bmr)
            w.hrSeries = TrainHR.series(samples)
        }
        w.prs = TrainMath.bests(in: ex, before: history)
        w.recovery = readiness.recovery
        history.insert(w, at: 0)
        save(w, kind: "workout", key: w.id)
        draft = nil
        Store.shared.deleteTrain(kind: "draft", key: "current")
        open = nil
        skipRest()
        stopTicker()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        summary = w
    }

    /// Throw away the workout on screen and start the plan day fresh.
    func discard() {
        guard let d = draft else { return }
        skipRest()
        stopTicker()
        open = nil
        setDraft(makeDraft(day: d.day))
    }

    func delete(_ w: TWorkout) {
        history.removeAll { $0.id == w.id }
        Store.shared.deleteTrain(kind: "workout", key: w.id)
    }

    // MARK: - Body weight and food

    func logWeight(_ lb: Double, waist: Double?, day: String? = nil) {
        guard lb > 50, lb < 500 else { return }
        let e = BodyEntry(day: day ?? today, lb: lb, waist: waist)
        weighIns.removeAll { $0.day == e.day }
        weighIns.append(e)
        weighIns.sort { $0.day < $1.day }
        save(e, kind: "body", key: e.day)
        // Keep the profile weight current: resting calories, strain calories and VO2 use it across the app.
        if e.day == weighIns.last?.day {
            var p = Profile.current
            p.weightKg = (lb / 2.20462 * 10).rounded() / 10
            Profile.current = p
        }
    }

    func deleteWeight(_ e: BodyEntry) {
        weighIns.removeAll { $0.day == e.day }
        Store.shared.deleteTrain(kind: "body", key: e.day)
    }

    var foodToday: FoodDay { food[today] ?? FoodDay() }

    /// The foods you log most (newest macros kept), for the learned quick-add row.
    var frequentFoods: [FoodItem] {
        var groups: [String: (count: Int, latest: FoodItem)] = [:]
        for it in foodLog {
            let key = it.name.lowercased().trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { continue }
            if let g = groups[key] {
                groups[key] = (g.count + 1, it.at >= g.latest.at ? it : g.latest)
            } else {
                groups[key] = (1, it)
            }
        }
        return groups.values.sorted { ($0.count, $0.latest.at) > ($1.count, $1.latest.at) }
            .prefix(6).map { $0.latest }
    }

    /// Log one food. An empty name is kept out of the learned quick-adds.
    func logFood(name: String, kcal: Int, protein: Int, carbs: Int, fat: Int) {
        let item = FoodItem(day: today, name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                            kcal: max(0, kcal), protein: max(0, protein), carbs: max(0, carbs), fat: max(0, fat))
        guard item.kcal + item.protein + item.carbs + item.fat > 0 else { return }
        foodLog.append(item)
        save(item, kind: "foodlog", key: item.id)
        var f = foodToday
        f.kcal += item.kcal; f.protein += item.protein; f.carbs += item.carbs; f.fat += item.fat
        food[today] = f
        save(f, kind: "food", key: today)
    }

    /// Remove one logged item and subtract it from that day's totals.
    func deleteFood(_ item: FoodItem) {
        guard foodLog.contains(where: { $0.id == item.id }) else { return }
        foodLog.removeAll { $0.id == item.id }
        Store.shared.deleteTrain(kind: "foodlog", key: item.id)
        var f = food[item.day] ?? FoodDay()
        f.kcal = max(0, f.kcal - item.kcal); f.protein = max(0, f.protein - item.protein)
        f.carbs = max(0, f.carbs - item.carbs); f.fat = max(0, f.fat - item.fat)
        food[item.day] = f
        save(f, kind: "food", key: item.day)
    }

    func resetFoodToday() {
        food[today] = FoodDay()
        save(FoodDay(), kind: "food", key: today)
        for it in foodLog where it.day == today { Store.shared.deleteTrain(kind: "foodlog", key: it.id) }
        foodLog.removeAll { $0.day == today }
    }

    // MARK: - Saving

    private func setDraft(_ d: TDraft) {
        draft = d
        save(d, kind: "draft", key: "current")
    }

    private func save<T: Encodable>(_ v: T, kind: String, key: String) {
        guard let data = try? JSONEncoder().encode(v), let json = String(data: data, encoding: .utf8) else { return }
        Store.shared.saveTrain(kind: kind, key: key, json: json)
    }

    private static func load<T: Decodable>(_ t: T.Type, kind: String) -> [(String, T)] {
        Store.shared.trainDocs(kind: kind).compactMap { row in
            (try? JSONDecoder().decode(T.self, from: Data(row.json.utf8))).map { (row.key, $0) }
        }
    }

    private static let idFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()
}
