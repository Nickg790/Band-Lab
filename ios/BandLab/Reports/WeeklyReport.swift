import Foundation

/// The weekly report: the main nights of the last 7 mornings (today included) vs the 7 mornings before.
/// Pure computation from `Engine.nights` and the check-ins, so it is cheap to rebuild whenever the nights change.
///
/// Day values (strain, steps, calories) of the latest night are left out: that cycle is still running, so its
/// numbers are only "so far" and would drag the week's averages down.
struct WeeklyReport {

    // MARK: - Types

    /// One averaged metric, this week vs last week.
    struct Metric: Identifiable {
        let id: String              // display name
        let icon: String
        let unit: String
        let decimals: Int
        let higherIsBetter: Bool?   // nil = neither direction is "good" (strain, calories)
        let thisWeek: Double?
        let lastWeek: Double?

        var change: Double? { thisWeek.flatMap { t in lastWeek.map { t - $0 } } }

        /// The change is big enough to call it up or down (more than 2 % of last week's value, like MetricCard).
        var isNoticeable: Bool {
            guard let c = change, let l = lastWeek else { return false }
            return abs(c) > 0.02 * max(abs(l), 1)
        }

        /// true = better, false = worse, nil = no direction / not noticeable.
        var isBetter: Bool? {
            guard isNoticeable, let c = change, let good = higherIsBetter else { return nil }
            return (c > 0) == good
        }

        /// Relative change in % of last week (for "a little" vs "a lot").
        var relativeChange: Double? {
            guard let c = change, let l = lastWeek, l != 0 else { return nil }
            return c / abs(l) * 100
        }
    }

    /// How one night differed from the week's average on one of recovery's inputs.
    struct Contributor: Identifiable {
        let id: String              // display name
        let unit: String
        let decimals: Int
        let diff: Double            // night minus week average, in `unit`
        let goodness: Double        // diff in units of the week's spread, signed so that positive = good for recovery
    }

    struct Highlight {
        let night: Night
        let contributors: [Contributor]   // HRV, resting HR, sleep (whichever are available)
        let drivers: [Contributor]        // the ones that clearly pushed this night's score (best: up, worst: down)
    }

    /// Recovery on mornings when a check-in question was answered yes vs no.
    struct HabitEffect: Identifiable {
        let id: String              // question id
        let text: String
        let yesAvg: Double
        let noAvg: Double
        let yesCount: Int
        let noCount: Int
        var diff: Double { yesAvg - noAvg }
    }

    struct WorkoutTotals {
        let count: Int
        let minutes: Double
        let strain: Double
    }

    // MARK: - Results

    static let minNights = 3

    let thisWeek: [Night]
    let lastWeek: [Night]
    let metrics: [Metric]
    let best: Highlight?
    let worst: Highlight?
    let bedtimeSpreadMin: Double?       // standard deviation of sleep onset, minutes
    let lastBedtimeSpreadMin: Double?
    let typicalBedtime: Int?            // minutes after midnight (average onset)
    let workouts: WorkoutTotals?        // nil when no night carries workout data
    let lastWorkouts: WorkoutTotals?
    let habits: [HabitEffect]
    let checkInMornings: Int            // this week's check-ins that match a night with a recovery score
    let warningNights: Int              // nights with >= 2 early-warning signs
    let excludesOngoingDay: Bool        // the latest night's (unfinished) day values were left out

    var hasEnoughNights: Bool { thisWeek.count >= Self.minNights }
    var hasLastWeek: Bool { !lastWeek.isEmpty }

    func metric(_ name: String) -> Metric? { metrics.first { $0.id == name } }

    // MARK: - Build

    init(nights: [Night], checkIns: [CheckIn], now: Date = Date(), calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        let weekStart = calendar.date(byAdding: .day, value: -6, to: today) ?? today
        let prevStart = calendar.date(byAdding: .day, value: -13, to: today) ?? today
        let main = nights.filter { $0.isNap != true }
        thisWeek = Array(main.filter { $0.date >= weekStart && $0.date <= now }.suffix(7))
        lastWeek = Array(main.filter { $0.date >= prevStart && $0.date < weekStart }.suffix(7))

        // The newest main night's cycle runs until the next sleep, so its day values are still growing.
        let ongoing = main.last?.onset
        let tw = thisWeek, lw = lastWeek
        excludesOngoingDay = tw.contains { $0.onset == ongoing }
        func dayValue(_ get: @escaping (Night) -> Double?) -> (Night) -> Double? {
            { $0.onset == ongoing ? nil : get($0) }
        }

        func make(_ name: String, _ icon: String, _ unit: String, _ decimals: Int, _ higher: Bool?,
                  _ get: (Night) -> Double?) -> Metric {
            Metric(id: name, icon: icon, unit: unit, decimals: decimals, higherIsBetter: higher,
                   thisWeek: Self.mean(tw.compactMap(get)), lastWeek: Self.mean(lw.compactMap(get)))
        }
        var m: [Metric] = [
            make("Recovery", "heart.circle", "%", 0, true) { $0.recovery },
            make("Heart rate variability", "waveform.path.ecg", "ms", 0, true) { $0.hrv },
            make("Resting heart rate", "heart", "bpm", 0, false) { $0.rhr },
            make("Sleep", "bed.double", "h", 1, true) { $0.asleepMin > 0 ? $0.asleepMin / 60 : nil },
            make("Sleep performance", "moon", "%", 0, true) { $0.sleepPerformanceOpt },
        ]
        if tw.contains(where: { $0.restorativePct != nil }) {
            m.append(make("Restorative sleep · estimate", "sparkles", "%", 0, true) { $0.restorativePct })
        }
        m.append(make("Day strain", "flame", "", 1, nil, dayValue { $0.dayStrain }))
        m.append(make("Steps", "figure.walk", "", 0, true, dayValue { $0.stepsD }))
        m.append(make("Calories", "bolt.heart", "kcal", 0, nil, dayValue { $0.calories }))
        metrics = m

        // Best and worst night by recovery, explained against this week's averages.
        let scored = tw.filter { $0.recovery != nil }.sorted { $0.recovery! < $1.recovery! }
        if let top = scored.last {
            best = Self.highlight(top, week: tw, best: true)
            worst = scored.count >= 2 ? Self.highlight(scored[0], week: tw, best: false) : nil
        } else {
            best = nil
            worst = nil
        }

        // Bedtime consistency.
        bedtimeSpreadMin = Self.spread(tw.map { Self.minutesFromNoon($0.onset, calendar) })
        lastBedtimeSpreadMin = Self.spread(lw.map { Self.minutesFromNoon($0.onset, calendar) })
        typicalBedtime = Self.mean(tw.map { Double(Self.minutesFromNoon($0.onset, calendar)) })
            .map { (Int($0.rounded()) + 720) % 1440 }

        // Workouts (only when the engine has workout detection data for at least one night).
        workouts = Self.totals(tw)
        lastWorkouts = Self.totals(lw)

        // Check-ins: recovery on mornings after "yes" vs after "no" (needs >= 2 of each).
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        var recoveryByDay: [String: Double] = [:]
        for n in tw { if let r = n.recovery { recoveryByDay[f.string(from: n.date)] = r } }
        let matched = checkIns.filter { recoveryByDay[$0.day] != nil }
        checkInMornings = matched.count
        let keys = Set(matched.flatMap { $0.answers.keys })
        habits = keys.compactMap { key -> HabitEffect? in
            var yes: [Double] = [], no: [Double] = []
            for c in matched {
                guard let answer = c.answers[key], let r = recoveryByDay[c.day] else { continue }
                if answer { yes.append(r) } else { no.append(r) }
            }
            guard yes.count >= 2, no.count >= 2, let y = Self.mean(yes), let n = Self.mean(no) else { return nil }
            return HabitEffect(id: key, text: JournalQuestion(rawValue: key)?.text ?? key.capitalized,
                               yesAvg: y, noAvg: n, yesCount: yes.count, noCount: no.count)
        }
        .sorted { abs($0.diff) > abs($1.diff) }

        warningNights = tw.filter { ($0.illnessSigns ?? 0) >= 2 }.count
    }

    // MARK: - Helpers

    static func mean(_ v: [Double]) -> Double? { v.isEmpty ? nil : v.reduce(0, +) / Double(v.count) }

    /// Sample standard deviation; nil with fewer than 2 values.
    static func standardDeviation(_ v: [Double]) -> Double? {
        guard v.count >= 2, let m = mean(v) else { return nil }
        return (v.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(v.count - 1)).squareRoot()
    }

    /// Spread of bedtimes in minutes; needs 3 nights to mean anything.
    private static func spread(_ minutes: [Int]) -> Double? {
        minutes.count >= 3 ? standardDeviation(minutes.map(Double.init)) : nil
    }

    /// Local clock time of `unix` as minutes after noon (0-1439), so 23:30 and 00:30 are 60 min apart, not 23 h.
    private static func minutesFromNoon(_ unix: Int, _ calendar: Calendar) -> Int {
        let c = calendar.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: TimeInterval(unix)))
        return ((c.hour ?? 0) * 60 + (c.minute ?? 0) - 720 + 1440) % 1440
    }

    private static func totals(_ nights: [Night]) -> WorkoutTotals? {
        guard nights.contains(where: { $0.workouts != nil }) else { return nil }
        let all = nights.flatMap { $0.workouts ?? [] }
        return WorkoutTotals(count: all.count, minutes: all.map(\.durationMin).reduce(0, +),
                             strain: all.map(\.strain).reduce(0, +))
    }

    /// Compares one night's HRV, resting HR and sleep with the week's averages. `goodness` is the difference in units
    /// of the week's own spread, so a 1 bpm move in a very steady resting HR can count as much as 10 ms of HRV.
    private static func highlight(_ n: Night, week: [Night], best: Bool) -> Highlight {
        func item(_ name: String, _ unit: String, _ decimals: Int, _ higherIsBetter: Bool,
                  _ get: (Night) -> Double?) -> Contributor? {
            let values = week.compactMap(get)
            guard let v = get(n), let avg = mean(values) else { return nil }
            let sd = standardDeviation(values) ?? 0
            let diff = v - avg
            let z = sd > 0 ? diff / sd : 0
            return Contributor(id: name, unit: unit, decimals: decimals, diff: diff, goodness: higherIsBetter ? z : -z)
        }
        let all = [
            item("HRV", "ms", 0, true) { $0.hrv },
            item("Resting heart rate", "bpm", 0, false) { $0.rhr },
            item("Sleep", "h", 1, true) { $0.asleepMin > 0 ? $0.asleepMin / 60 : nil },
        ].compactMap { $0 }
        // Half a standard deviation or more in the direction of the score counts as a driver; the top two are shown.
        let drivers = all.filter { best ? $0.goodness >= 0.5 : $0.goodness <= -0.5 }
            .sorted { best ? $0.goodness > $1.goodness : $0.goodness < $1.goodness }
        return Highlight(night: n, contributors: all, drivers: Array(drivers.prefix(2)))
    }

    /// Number formatting shared by the report views: thousands separators for big values.
    static func format(_ v: Double, decimals: Int, signed: Bool = false) -> String {
        if abs(v) >= 1000 {
            let s = v.formatted(.number.precision(.fractionLength(0)))
            return signed && v > 0 ? "+" + s : s
        }
        return String(format: signed ? "%+.\(decimals)f" : "%.\(decimals)f", v)
    }

    static func duration(_ minutes: Double) -> String {
        let m = Int(minutes.rounded())
        return m >= 60 ? "\(m / 60) h \(m % 60) min" : "\(m) min"
    }

    static func clock(_ minutesAfterMidnight: Int) -> String {
        guard let d = Calendar.current.date(bySettingHour: minutesAfterMidnight / 60, minute: minutesAfterMidnight % 60,
                                            second: 0, of: Date()) else { return "" }
        return d.formatted(date: .omitted, time: .shortened)
    }

    /// Bedtime spread rounded to 5 minutes (the onset itself is only accurate to a few minutes).
    static func roundedSpread(_ sd: Double) -> Int { max(5, Int((sd / 5).rounded()) * 5) }

    // MARK: - Plain-language text

    /// "Your bedtime varied by about 45 min, …".
    var bedtimeText: String? {
        guard let sd = bedtimeSpreadMin else { return nil }
        let r = Self.roundedSpread(sd)
        var s = "Your bedtime varied by about \(r) min"
        if let t = typicalBedtime { s += " around \(Self.clock(t))" }
        s += ". "
        s += sd < 30 ? "That's steady — nice." : sd < 60 ? "Fairly steady." :
            "That's quite a spread; a steadier bedtime usually helps sleep and recovery."
        if let last = lastBedtimeSpreadMin { s += " Last week: about \(Self.roundedSpread(last)) min." }
        return s
    }

    /// The opening sentence (uses nights only), e.g. "A solid week: recovery up 6 points, mostly from more sleep."
    var headline: String {
        guard let rec = metric("Recovery"), let avg = rec.thisWeek else {
            return "Here's your week: \(thisWeek.count) nights tracked, but no recovery scores yet."
        }
        let mood = avg >= 67 ? "A strong week" : avg >= 50 ? "A solid week" : avg >= 34 ? "A mixed week" : "A tough week"
        let avgText = "\(Int(avg.rounded())) % on average"
        guard let change = rec.change else {
            return "\(mood): recovery \(avgText). There's no earlier week to compare with yet."
        }
        let points = Int(abs(change).rounded())
        if points < 2 { return "\(mood): recovery about the same as last week (\(avgText))." }
        var s = "\(mood): recovery \(change > 0 ? "up" : "down") \(points) points (\(avgText))"
        if let why = recoveryDriver(up: change > 0) { s += ", mostly from \(why)" }
        return s + "."
    }

    /// The input of recovery that moved most in the same direction as recovery, in words, e.g. "more sleep (+0.6 h a night)".
    /// Resting HR moves less in relative terms than HRV or sleep, so its % change counts double.
    private func recoveryDriver(up: Bool) -> String? {
        var options: [(score: Double, text: String)] = []
        if let s = metric("Sleep"), let c = s.change, let p = s.relativeChange {
            options.append((p, (c > 0 ? "more sleep (" : "less sleep (") + Self.format(c, decimals: 1, signed: true) + " h a night)"))
        }
        if let h = metric("Heart rate variability"), let c = h.change, let p = h.relativeChange {
            options.append((p, (c > 0 ? "higher HRV (" : "lower HRV (") + Self.format(c, decimals: 0, signed: true) + " ms)"))
        }
        if let r = metric("Resting heart rate"), let c = r.change, let p = r.relativeChange {
            options.append((-2 * p, (c < 0 ? "a lower resting heart rate (" : "a higher resting heart rate (")
                            + Self.format(c, decimals: 0, signed: true) + " bpm)"))
        }
        let fitting = options.filter { up ? $0.score >= 3 : $0.score <= -3 }
        let pick = up ? fitting.max { $0.score < $1.score } : fitting.min { $0.score < $1.score }
        return pick?.text
    }

    /// The one-paragraph summary at the top of the report.
    var summary: String {
        var parts = [headline]
        if let s = metric("Sleep")?.thisWeek {
            var t = "You slept \(Self.format(s, decimals: 1)) h a night"
            if let p = metric("Sleep performance")?.thisWeek { t += " (\(Int(p.rounded())) % of what you needed)" }
            parts.append(t + ".")
        }
        if let w = workouts, w.count > 0 {
            parts.append("You trained \(w.count == 1 ? "once" : "\(w.count) times") for \(Self.duration(w.minutes)) in total.")
        }
        if let sd = bedtimeSpreadMin {
            parts.append(sd < 30 ? "Your bedtimes were steady."
                         : sd < 60 ? "Your bedtimes varied by about \(Self.roundedSpread(sd)) min."
                         : "Your bedtimes moved around by about \(Self.roundedSpread(sd)) min — a steadier routine may help.")
        }
        if let h = habits.first, abs(h.diff) >= 10 {
            let shortQ = h.text.trimmingCharacters(in: CharacterSet(charactersIn: "?"))
            parts.append("Mornings after “\(shortQ)” = yes had \(Int(abs(h.diff).rounded())) points \(h.diff > 0 ? "higher" : "lower") recovery (small sample).")
        }
        if warningNights > 0 {
            parts.append("\(warningNights == 1 ? "One night" : "\(warningNights) nights") showed several early-warning signs (temperature, resting heart rate, breathing) — not a diagnosis, but worth taking it easy.")
        }
        return parts.joined(separator: " ")
    }
}
