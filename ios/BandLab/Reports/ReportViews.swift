import SwiftUI

// MARK: - shared bits

/// Up/down arrow coloured like MetricCard: green = the good direction, yellow = the other way, grey dot = no change.
struct ChangeArrow: View {
    let now: Double?
    let before: Double?
    let higherIsBetter: Bool?

    var body: some View {
        if let v = now, let b = before, abs(v - b) > 0.02 * Swift.max(abs(b), 1) {
            let up = v > b
            Image(systemName: up ? "arrowtriangle.up.fill" : "arrowtriangle.down.fill")
                .font(.system(size: 9))
                .foregroundStyle(higherIsBetter.map { up == $0 ? Theme.green : Theme.yellow } ?? Color.secondary)
        } else {
            Circle().fill(Color.secondary.opacity(0.6)).frame(width: 5, height: 5)
        }
    }
}

private func sectionTitle(_ s: String) -> some View {
    Text(s).font(.footnote.weight(.bold)).tracking(0.8).foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
}

private func format(_ v: Double?, _ decimals: Int) -> String {
    guard let v else { return "–" }
    if v >= 1000 { return v.formatted(.number.precision(.fractionLength(0))) }
    return String(format: "%.\(decimals)f", v)
}

private func card<C: View>(@ViewBuilder _ content: () -> C) -> some View {
    VStack(alignment: .leading, spacing: 10, content: content)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
}

// MARK: - weekly report

/// "This week" card at the top of Trends.
struct ThisWeekCard: View {
    let report: WeeklyReport

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("THIS WEEK", systemImage: "calendar").font(.footnote.weight(.bold)).tracking(0.8)
                Spacer()
                Text("vs the week before").font(.caption).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }
            if report.thisWeek.isEmpty {
                Text("No nights in the last 7 days yet.").font(.subheadline).foregroundStyle(.secondary)
            } else {
                HStack(alignment: .top) {
                    tile("Recovery", report.recovery, suffix: "%")
                    tile("Sleep", report.sleepHours, hours: true)
                    tile("Strain", report.strain)
                }
            }
        }
        .padding(14)
        .background(LinearGradient(colors: [Theme.accent.opacity(0.35), Theme.card], startPoint: .topLeading,
                                   endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.accent.opacity(0.5), lineWidth: 1))
    }

    private func tile(_ name: String, _ m: WeeklyReport.Metric?, suffix: String = "", hours: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name.uppercased()).font(.caption2.weight(.bold)).foregroundStyle(.secondary)
            HStack(spacing: 5) {
                Text(hours ? (m?.now.map { ClockMath.hm($0 * 60) } ?? "–") : format(m?.now, m?.decimals ?? 0) + suffix)
                    .font(.title3.weight(.bold)).monospacedDigit()
                    .foregroundStyle(name == "Recovery" ? Theme.recovery(m?.now) : Color.primary)
                ChangeArrow(now: m?.now, before: m?.before, higherIsBetter: m?.higherIsBetter)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct WeeklyReportView: View {
    @EnvironmentObject var engine: Engine
    @AppStorage(Reports.morningKey) private var morningOn = true
    @AppStorage(Reports.weeklyKey) private var weeklyOn = true

    private var report: WeeklyReport { WeeklyReport.make(nights: engine.nights, checkIns: Store.shared.checkIns()) }

    var body: some View {
        let r = report
        ScrollView {
            VStack(spacing: 14) {
                Text("Your last 7 nights compared with the 7 before. Arrows: green = better, yellow = worse.")
                    .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                if r.thisWeek.isEmpty {
                    card { Text("No nights in the last 7 days yet. Wear the band to sleep and check back.") }
                } else {
                    averages(r)
                    highlights(r)
                    consistency(r)
                    workouts(r)
                    checkIns(r)
                }
                settings
            }
            .padding()
        }
        .navigationTitle("This week")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func averages(_ r: WeeklyReport) -> some View {
        card {
            HStack {
                sectionTitle("AVERAGES")
                Text("last week").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(r.metrics) { m in
                HStack(spacing: 10) {
                    Image(systemName: m.icon).foregroundStyle(.secondary).frame(width: 24)
                    Text(m.name).font(.subheadline)
                    Spacer()
                    Text(value(m.now, m)).font(.subheadline.weight(.bold)).monospacedDigit()
                        .foregroundStyle(Theme.versusUsual(m.now, usual: m.before, higherIsBetter: m.higherIsBetter))
                    ChangeArrow(now: m.now, before: m.before, higherIsBetter: m.higherIsBetter).frame(width: 12)
                    Text(value(m.before, m)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        .frame(width: 64, alignment: .trailing)
                }
            }
            Text("Strain, steps and calories count finished days only (today is still running).")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func value(_ v: Double?, _ m: WeeklyReport.Metric) -> String {
        guard let v else { return "–" }
        if m.name == "Sleep" { return ClockMath.hm(v * 60) }
        return format(v, m.decimals) + (m.unit.isEmpty || m.unit == "kcal" ? "" : (m.unit == "%" ? "%" : " " + m.unit))
    }

    @ViewBuilder private func highlights(_ r: WeeklyReport) -> some View {
        if let b = r.best { highlight("BEST NIGHT", b, color: Theme.green) }
        if let w = r.worst, w.night.onset != r.best?.night.onset { highlight("TOUGHEST NIGHT", w, color: Theme.red) }
    }

    private func highlight(_ title: String, _ h: WeeklyReport.Highlight, color: Color) -> some View {
        card {
            HStack {
                sectionTitle(title)
                Text(h.night.date.formatted(.dateTime.weekday(.wide))).font(.caption).foregroundStyle(.secondary)
                Text("\(Int((h.night.recovery ?? 0).rounded()))%").font(.headline.weight(.bold))
                    .foregroundStyle(Theme.recovery(h.night.recovery))
            }
            ForEach(h.reasons, id: \.self) { reason in
                Label(reason, systemImage: "circle.fill").font(.subheadline)
                    .labelStyle(BulletLabel(color: color))
            }
        }
    }

    private func consistency(_ r: WeeklyReport) -> some View {
        card {
            sectionTitle("BEDTIME CONSISTENCY")
            HStack {
                Text(r.onsetSD.map { "Bedtimes vary by about ±\(Int($0.rounded())) min" } ?? "Need at least 2 nights")
                    .font(.subheadline)
                Spacer()
                ChangeArrow(now: r.onsetSD, before: r.onsetSDBefore, higherIsBetter: false)
            }
            Text(consistencyNote(r.onsetSD) + (r.onsetSDBefore.map { " Last week ±\(Int($0.rounded())) min." } ?? ""))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func consistencyNote(_ sd: Double?) -> String {
        guard let sd else { return "" }
        if sd <= 30 { return "Very regular." }
        if sd <= 60 { return "Fairly regular." }
        return "Irregular: a steadier bedtime usually helps recovery."
    }

    private func workouts(_ r: WeeklyReport) -> some View {
        card {
            sectionTitle("WORKOUTS")
            HStack {
                Text("\(r.workouts) workout\(r.workouts == 1 ? "" : "s") · strain \(String(format: "%.1f", r.workoutStrain)) total")
                    .font(.subheadline)
                Spacer()
                ChangeArrow(now: Double(r.workouts), before: Double(r.workoutsBefore), higherIsBetter: nil)
            }
            Text("Last week: \(r.workoutsBefore) · strain \(String(format: "%.1f", r.workoutStrainBefore)). Detected automatically.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func checkIns(_ r: WeeklyReport) -> some View {
        card {
            sectionTitle("WHAT MOVED RECOVERY")
            if r.factors.isEmpty {
                Text(r.checkInsThisWeek == 0
                     ? "No morning check-ins this week. Answer them on Today to see what affects your recovery."
                     : "Not enough check-ins to compare yet (a question needs at least 2 yes and 2 no answers this week).")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                ForEach(r.factors) { f in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(f.question.text).font(.subheadline)
                            Spacer()
                            Text(String(format: "%+.0f%%", f.diff)).font(.subheadline.weight(.bold)).monospacedDigit()
                                .foregroundStyle(abs(f.diff) < 3 ? Color.secondary : f.diff > 0 ? Theme.green : Theme.yellow)
                        }
                        Text("Recovery \(Int(f.yesAvg.rounded()))% after yes (\(f.yes)) vs \(Int(f.noAvg.rounded()))% after no (\(f.no))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("A few days only: a hint, not proof.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var settings: some View {
        card {
            sectionTitle("NOTIFICATIONS")
            Toggle("Morning summary after each night", isOn: $morningOn).font(.subheadline)
            Toggle("Weekly report on Sunday evening", isOn: $weeklyOn).font(.subheadline)
            Text("The weekly one only arrives if Band Lab is running then (band connected).")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct BulletLabel: LabelStyle {
    let color: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle().fill(color).frame(width: 6, height: 6)
            configuration.title
        }
    }
}

// MARK: - body clock

/// Small card in InsightsStack.
struct BodyClockCard: View {
    @ObservedObject var clock = BodyClock.shared

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "clock.arrow.circlepath").font(.title3).foregroundStyle(Theme.sleep).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text("BODY CLOCK").font(.footnote.weight(.bold)).tracking(0.8).foregroundStyle(.secondary)
                Text(line).font(.subheadline)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
    }

    private var line: String {
        guard let r = clock.result else { return clock.busy ? "Analysing your nights…" : "Not analysed yet" }
        guard r.enough, let low = r.lowPoint, let type = r.chronotype else {
            let more = BodyClockResult.minNights - r.nightsUsed
            return "Needs \(more) more night\(more == 1 ? "" : "s") of band data"
        }
        return "Low point ≈ \(ClockMath.clock(low)) · \(type.rawValue) · estimate"
    }
}

struct BodyClockDetail: View {
    @EnvironmentObject var engine: Engine
    @ObservedObject var clock = BodyClock.shared

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                if let r = clock.result, r.enough, let low = r.lowPoint {
                    card {
                        sectionTitle("YOUR BODY-CLOCK LOW POINT")
                        Text("≈ \(ClockMath.clock(low))").font(.system(size: 40, weight: .bold)).monospacedDigit()
                        if let t = r.chronotype {
                            Text(t.rawValue).font(.headline).foregroundStyle(Theme.sleep)
                            Text(t.blurb).font(.subheadline).foregroundStyle(.secondary)
                        }
                        Text("From \(r.nightsUsed) nights. Estimate.").font(.caption).foregroundStyle(.secondary)
                    }
                    markers(r)
                    wake(r)
                    window(r)
                    socialJetLag(r)
                } else {
                    card {
                        sectionTitle("BODY CLOCK")
                        if let r = clock.result {
                            let more = BodyClockResult.minNights - r.nightsUsed
                            Text("Needs \(max(1, more)) more night\(more == 1 ? "" : "s") with band data (\(r.nightsUsed) of \(BodyClockResult.minNights) so far).")
                        } else {
                            Text(clock.busy ? "Analysing your nights…" : "Not analysed yet.")
                        }
                    }
                }
                about
            }
            .padding()
        }
        .navigationTitle("Body clock")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if clock.result == nil { clock.refresh(nights: engine.nights) } }
    }

    private func markers(_ r: BodyClockResult) -> some View {
        card {
            sectionTitle("HOW WE FOUND IT")
            row("Lowest heart rate (30-min average)", r.hrLow.map(ClockMath.clock) ?? "–")
            row("Warmest wrist skin", r.tempPeak.map(ClockMath.clock) ?? "–")
            row("Sleep midpoint", r.midpoint.map(ClockMath.clock) ?? "–")
        }
    }

    @ViewBuilder private func wake(_ r: BodyClockResult) -> some View {
        if let w = r.wake, let gap = r.wakeGap {
            let good = gap >= 120, close = gap < 60
            card {
                sectionTitle(r.wakeIsAlarm ? "YOUR ALARM" : "YOUR USUAL WEEKDAY WAKE")
                HStack {
                    Text(ClockMath.clock(w)).font(.title2.weight(.bold)).monospacedDigit()
                    Spacer()
                    Text(gap >= 0 ? "\(ClockMath.hm(gap)) after the low point" : "\(ClockMath.hm(gap)) before the low point")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(good ? Theme.green : close ? Theme.red : Theme.yellow)
                }
                Text(good ? "Good: you wake well after your body-clock low point, when your body is already warming up."
                     : close ? "Close to or before your low point: mornings may feel groggy. A later wake or an earlier body clock (morning light, earlier bedtime) helps."
                     : "A bit close to your low point. Waking an hour later, or getting bright light early, may make mornings easier.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func window(_ r: BodyClockResult) -> some View {
        if let bed = r.bedWindow, let wake = r.wakeWindow {
            card {
                sectionTitle("SUGGESTED WINDOW")
                row("Bedtime", "\(ClockMath.clock(bed.lowerBound)) – \(ClockMath.clock(bed.upperBound))")
                row("Wake", "\(ClockMath.clock(wake.lowerBound)) – \(ClockMath.clock(wake.upperBound))")
                Text("Wake 2–3 h after the low point; bedtime leaves room for your sleep need (\(ClockMath.hm(r.sleepNeedMin))) plus ~15 min to fall asleep.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func socialJetLag(_ r: BodyClockResult) -> some View {
        card {
            sectionTitle("SOCIAL JET LAG")
            if let sjl = r.socialJetLag, let wd = r.weekdayMid, let we = r.weekendMid {
                HStack {
                    Text(ClockMath.hm(sjl)).font(.title2.weight(.bold)).monospacedDigit()
                        .foregroundStyle(abs(sjl) < 60 ? Theme.green : abs(sjl) < 120 ? Theme.yellow : Theme.red)
                    Text(sjl >= 0 ? "later on weekends" : "earlier on weekends").foregroundStyle(.secondary)
                }
                row("Weekday sleep midpoint", ClockMath.clock(wd))
                row("Weekend sleep midpoint", ClockMath.clock(we))
                Text(abs(sjl) < 60 ? "Small: your weekend rhythm matches your week."
                     : "Shifting your sleep on weekends is like flying across time zones every week. Keeping it under an hour helps Monday mornings.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Needs at least 2 weekday and 2 weekend nights (last 4 weeks).").font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private var about: some View {
        Text("This is an estimate from your band's heart rate and wrist temperature, not a lab measurement. Your heart rate is lowest and your wrist warmest around the time your core body temperature bottoms out — the low point of your body clock. Late nights, alcohol, illness or a hot room can shift a single night, so it uses the average of up to 14 nights.")
            .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k).font(.subheadline)
            Spacer()
            Text(v).font(.subheadline.weight(.semibold)).monospacedDigit()
        }
    }
}
