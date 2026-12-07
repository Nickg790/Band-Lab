import Foundation

/// "How bad was last night, and how will today go?"
///
/// 1. Severity from hours asleep vs your need, made one step worse when the last 3 nights left 6 h+ of debt.
/// 2. An energy curve for the rest of the day from the classic two-process model of alertness (Borbély / Åkerstedt):
///    sleep pressure S builds while awake (time constant 18.2 h) and drains while asleep (4.2 h), a 24-h body-clock
///    wave lines up with YOUR usual sleep (peak alertness ~14 h after your usual mid-sleep), plus grogginess for the
///    first ~1-2 h after waking. Your real nights and naps of the last 4 days are run through it, then the same is run
///    with last night as a full night ("a normal day"). The gap between the two is how much worse you should feel.
/// The scale is relative, not a lab measure: it says when you'll be tired and how much compared with normal.
enum SleepImpact {
    struct Hour: Identifiable {
        var id: Date { time }
        let time: Date
        let energy: Double        // 0-100, today
        let normal: Double        // 0-100, same day after a full night
        var deficit: Double { normal - energy }
        var label: String { SleepImpact.feel(deficit) }
    }

    struct Report {
        let level: Int            // 0 fine … 4 very little sleep
        let title: String
        let verdict: String
        let asleepH: Double
        let needH: Double
        let debt3H: Double        // shortfall over the last 3 nights
        let wake: Date
        let bed: Date             // suggested bedtime tonight
        let usualBed: Date
        let hours: [Hour]
        let dip: Date?            // lowest energy in the middle of the day
        let tips: [String]
        var napWorthIt: Bool { level >= 2 }
    }

    static func feel(_ deficit: Double) -> String {
        deficit < 5 ? "Normal" : deficit < 10 ? "A bit tired" : deficit < 18 ? "Tired" : "Very tired"
    }

    // MARK: model

    private static let tauWake = 18.2, tauSleep = 4.2

    /// Usual mid-sleep and bedtime as hours after midnight (can be > 24 for after-midnight bedtimes handled by wrap).
    private static func usualClock(_ nights: [Night]) -> (mid: Double, bed: Double) {
        let recent = nights.suffix(7)
        guard !recent.isEmpty else { return (4, 0) }
        func hour(_ u: Int) -> Double {
            let c = Calendar.current.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: TimeInterval(u)))
            return Double(c.hour ?? 0) + Double(c.minute ?? 0) / 60
        }
        // circular mean on the 24-h clock
        func mean(_ hs: [Double]) -> Double {
            let a = hs.map { $0 / 24 * 2 * .pi }
            let x = a.map(cos).reduce(0, +), y = a.map(sin).reduce(0, +)
            var h = atan2(y, x) / (2 * .pi) * 24
            if h < 0 { h += 24 }
            return h
        }
        return (mean(recent.map { hour(($0.onset + $0.wake) / 2) }), mean(recent.map { hour($0.onset) }))
    }

    /// Energy at each step (10 min) from `from` to `to`, given sleep periods (unix s).
    private static func curve(sleeps: [(Int, Int)], from: Int, to: Int, start: Int, mid: Double,
                              wakeTimes: [Int]) -> [(Int, Double)] {
        var s = 0.35
        var out: [(Int, Double)] = []
        let dt = 600
        var t = start
        while t <= to {
            let asleep = sleeps.contains { $0.0 <= t && t < $0.1 }
            let h = Double(dt) / 3600
            if asleep { s *= exp(-h / tauSleep) } else { s += (1 - s) * (1 - exp(-h / tauWake)) }
            if t >= from && !asleep {
                let clock = Calendar.current.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: TimeInterval(t)))
                let hr = Double(clock.hour ?? 0) + Double(clock.minute ?? 0) / 60
                let c = cos(2 * .pi * (hr - (mid + 14)) / 24)            // body clock: peak ~14 h after mid-sleep
                let sinceWake = wakeTimes.filter { $0 <= t }.max().map { Double(t - $0) / 3600 } ?? 10
                let inertia = 22 * exp(-sinceWake / 0.6)                  // grogginess right after waking
                out.append((t, max(0, min(100, 100 * (1 - s) + 10 * c - inertia + 5))))
            }
            t += dt
        }
        return out
    }

    static func report(nights all: [Night] = Engine.shared.nights, naps: [Night] = Engine.shared.naps,
                       now: Date = Date()) -> Report? {
        let nights = all.filter { $0.isNap != true }
        guard let n = nights.last, n.asleepMin > 0 else { return nil }
        let wake = n.wake
        guard now.timeIntervalSince1970 - Double(wake) < 20 * 3600 else { return nil }   // only for today
        let asleepH = n.asleepMin / 60, needH = max(6, n.sleepNeedMin / 60)
        let last3 = nights.suffix(3)
        let debt3 = last3.reduce(0) { $0 + max(0, $1.sleepNeedMin - $1.asleepMin) } / 60
        var level = asleepH >= 0.85 * needH && asleepH >= 6.5 ? 0 : asleepH >= 6 ? 1 : asleepH >= 4.5 ? 2 : asleepH >= 3 ? 3 : 4
        if level >= 1 && level < 4 && debt3 >= 6 { level += 1 }

        let clock = usualClock(Array(nights))
        // Tonight's usual bedtime: the next time the clock reads the usual bedtime, at least 10 h after waking.
        let cal = Calendar.current
        let wakeDate = Date(timeIntervalSince1970: TimeInterval(wake))
        var usualBed = cal.date(bySettingHour: Int(clock.bed), minute: Int((clock.bed - floor(clock.bed)) * 60), second: 0, of: wakeDate)!
        while usualBed.timeIntervalSince(wakeDate) < 10 * 3600 { usualBed = cal.date(byAdding: .day, value: 1, to: usualBed)! }
        let earlier = level >= 3 ? 75.0 : level == 2 ? 45 : level == 1 ? 20 : 0
        let bed = usualBed.addingTimeInterval(-earlier * 60)

        let start = wake - 4 * 86_400
        let sleeps = (nights + naps).filter { $0.wake > start }.map { ($0.onset, $0.wake) }
        let wakes = (nights + naps).map(\.wake)
        let end = Int(usualBed.timeIntervalSince1970)
        let today = curve(sleeps: sleeps, from: wake, to: end, start: start, mid: clock.mid, wakeTimes: wakes)
        // Same days, but last night as a full night (need) ending at the same wake time.
        let fullOnset = wake - Int(max(needH, asleepH) * 3600 / 0.95)
        let normalSleeps = sleeps.filter { $0.1 != wake } + [(fullOnset, wake)]
        let normal = curve(sleeps: normalSleeps, from: wake, to: end, start: start, mid: clock.mid, wakeTimes: wakes)
        let normalAt = Dictionary(normal.map { ($0.0, $0.1) }, uniquingKeysWith: { a, _ in a })
        var hours: [Hour] = []
        for (t, e) in today where (t - wake) % 3600 < 600 {
            hours.append(Hour(time: Date(timeIntervalSince1970: TimeInterval(t)), energy: e, normal: normalAt[t] ?? e))
        }
        // The dip: lowest energy from 3 h after waking to 4 h before bed.
        let mids = hours.filter { $0.time.timeIntervalSince(wakeDate) >= 3 * 3600 && usualBed.timeIntervalSince($0.time) >= 4 * 3600 }
        let dip = mids.min(by: { $0.energy < $1.energy })?.time

        let avgDeficit = hours.isEmpty ? 0 : hours.map(\.deficit).reduce(0, +) / Double(hours.count)
        let t = { (d: Date) in d.formatted(date: .omitted, time: .shortened) }
        let dipText = dip.map { " around \(t($0))" } ?? ""
        let title = ["Good sleep", "A little short", "Short night", "Rough night", "Very little sleep"][level]
        let verdict: String
        switch level {
        case 0: verdict = "You should feel normal today."
        case 1: verdict = "You'll be fine. Maybe a small dip\(dipText)."
        case 2: verdict = "You'll get through it, but expect to feel tired\(dipText). Mornings will feel slow."
        case 3: verdict = (avgDeficit >= 15 ? "A rough day: tired most of the day" : "A rough day: tired for good parts of the day") + ", worst\(dipText). Focus and mood take the hit, but you'll be OK."
        default: verdict = "Very tired all day, worst\(dipText). Your reactions and judgement are much slower than normal: no driving when drowsy, keep the day simple."
        }

        var tips: [String] = []
        let lightBy = wakeDate.addingTimeInterval(45 * 60)
        let coffee = wakeDate.addingTimeInterval(75 * 60)
        let cutoff = bed.addingTimeInterval(-8 * 3600)
        if level >= 1 { tips.append("Get outside in daylight for 10+ minutes by \(t(lightBy)). It's the fastest way to switch your brain on.") }
        if level >= 1 { tips.append("Coffee works best from about \(t(coffee)); last cup by \(t(max(cutoff, coffee))) so it doesn't cost you tonight's sleep.") }
        if level >= 2, let d = dip {
            tips.append("A 20-minute nap around \(t(d.addingTimeInterval(-30 * 60))) clears most of the dip. Longer than 30 min and you wake up groggy." + (level >= 4 ? " Or one 90-minute nap before \(t(bed.addingTimeInterval(-7 * 3600)))." : ""))
        }
        if level >= 2 { tips.append(level >= 3 ? "Easy movement only today: a walk helps, hard training lowers tomorrow's recovery." : "Keep training moderate; a walk at the dip helps more than more caffeine.") }
        if level >= 2 { tips.append("Eat light at lunch and drink water: big meals deepen the afternoon slump.") }
        if level >= 3 { tips.append("Don't drive when you feel drowsy, especially\(dipText.isEmpty ? " in the afternoon" : dipText).") }
        if level >= 1 { tips.append("Bed by \(t(bed)) tonight pays most of it back. Don't sleep in much tomorrow, it shifts your clock later.") }
        return Report(level: level, title: title, verdict: verdict, asleepH: asleepH, needH: needH, debt3H: debt3,
                      wake: wakeDate, bed: bed, usualBed: usualBed, hours: hours, dip: dip, tips: tips)
    }
}
