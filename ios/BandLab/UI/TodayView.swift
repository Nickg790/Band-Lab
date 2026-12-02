import SwiftUI

struct TodayView: View {
    @EnvironmentObject var link: BandLink
    @EnvironmentObject var engine: Engine
    @EnvironmentObject var tracker: DayTracker
    @State private var offset = 0

    /// Today's live values (strain, calories, steps) when looking at the latest night.
    private var live: DayLive? { offset == 0 ? tracker.today : nil }          // 0 = latest night, 1 = the one before, …

    private var index: Int? { engine.nights.isEmpty ? nil : max(0, engine.nights.count - 1 - offset) }
    private var night: Night? { index.map { engine.nights[$0] } }
    private var prior: [Night] { index.map { Array(engine.nights[..<$0].suffix(30)) } ?? [] }

    /// The day after the shown night is still running (today): daily totals show progress toward your usual day.
    private var inProgress: Bool {
        guard offset == 0, let n = night else { return false }
        return live != nil || Date().timeIntervalSince(n.date) < 20 * 3600
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    StatusChip()
                    AlertsStack()
                    dayPicker
                    HStack(spacing: 6) {
                        NavigationLink { SleepDetail(night: night, prior: prior) } label: {
                            Dial(label: "Sleep", value: night?.sleepPerformance, max: 100, unit: "%",
                                 color: Theme.sleepPerformance(night?.sleepPerformance))
                        }
                        NavigationLink { RecoveryDetail(night: night, prior: prior) } label: {
                            Dial(label: "Recovery", value: night?.recovery, max: 100, unit: "%",
                                 color: Theme.recovery(night?.recovery), big: true)
                        }
                        NavigationLink { StrainDetail(night: night, prior: prior) } label: {
                            Dial(label: live == nil ? "Strain" : "Strain · live", value: live?.strain ?? night?.dayStrain,
                                 max: 21, unit: "", color: Theme.strain, decimals: 1)
                        }
                    }
                    .buttonStyle(.plain)

                    if let n = night {
                        InsightCard(night: n)
                        InsightsStack(night: n)
                        if let target = StrainScale.target(recovery: n.recovery), offset == 0 {
                            StrainTargetBar(strain: live?.strain ?? 0, target: target)
                        }
                        AlarmChip()
                        if offset == 0 { StressCard(day: tracker.today) }
                        VStack(spacing: 8) {
                            // Every "usual" here is your daily average over the last 30 days (Baselines), band nights
                            // first and imported WHOOP days to fill the gaps.
                            nightly("waveform.path.ecg", "Heart rate variability", n.hrv, "ms", .hrv, n, better: true)
                            nightly("heart", "Resting heart rate", n.rhr, "bpm", .rhr, n, better: false)
                            nightly("lungs", "Respiratory rate", n.respRate, "/min", .respRate, n, decimals: 1, better: false)
                            nightly("moon", "Sleep performance", n.sleepPerformance > 0 ? n.sleepPerformance : nil, "%",
                                    .sleepPerformance, n, better: true)
                            nightly("bed.double.fill", "Hours of sleep", n.asleepMin > 0 ? n.asleepMin / 60 : nil, "h",
                                    .sleepHours, n, decimals: 1, better: true)
                            nightly("moon.zzz", "Deep sleep (estimate)", n.deepMin, "min", .deepMin, n, better: true)
                            nightly("sparkles", "REM sleep (estimate)", n.remMin, "min", .remMin, n, better: true)
                            dailyTotals(n)
                            nightly("bed.double", "Sleep efficiency", n.efficiency, "%", .efficiency, n, better: true)
                            nightly("thermometer.medium", "Skin temperature", n.skinTempC, "°C", .skinTemp, n,
                                    decimals: 1, better: nil)
                            nightly("drop", "Blood oxygen", n.spo2, "%", .spo2, n, decimals: 1, better: true)
                            NavigationLink { VO2Detail() } label: {
                                MetricCard(icon: "lungs.fill", name: "VO₂ max", value: Fitness.vo2(engine.nights)?.value,
                                           unit: "", base: nil, higherIsBetter: nil,
                                           note: Fitness.vo2(engine.nights).map { $0.category } ?? "tap for details")
                            }
                            .buttonStyle(.plain)
                        }
                    } else {
                        ContentUnavailableView("No nights yet", systemImage: "moon.zzz",
                                               description: Text("Wear the band tonight. Your first night appears after the morning sync."))
                        AlarmChip()
                    }
                }
                .padding()
            }
            .refreshable { link.syncNow(); engine.recompute() }
            .onAppear { Baselines.refreshDaytimeIfNeeded() }
            .navigationTitle("Today")
        }
    }

    private var dayPicker: some View {
        HStack {
            Button { offset = min(offset + 1, max(0, engine.nights.count - 1)) } label: { Image(systemName: "chevron.left") }
                .disabled(offset >= engine.nights.count - 1)
            Spacer()
            Text(night.map { offset == 0 ? "Today · " + $0.date.formatted(.dateTime.weekday(.wide).month().day())
                                         : $0.date.formatted(.dateTime.weekday(.wide).month().day()) } ?? "Today")
                .font(.subheadline.weight(.semibold))
            Spacer()
            Button { offset = max(0, offset - 1) } label: { Image(systemName: "chevron.right") }
                .disabled(offset == 0)
        }
        .padding(.horizontal, 6)
    }

    /// A nightly metric vs your usual (30-day daily average, WHOOP long-term average while there are < 7 days).
    private func nightly(_ icon: String, _ name: String, _ value: Double?, _ unit: String, _ metric: Baselines.Nightly,
                         _ n: Night, decimals: Int = 0, better: Bool?) -> some View {
        let usual = Baselines.nightly(metric, before: n.date, nights: engine.nights, whoop: engine.whoopDays)
        return MetricCard(icon: icon, name: name, value: value, unit: unit, base: usual?.value, decimals: decimals,
                          higherIsBetter: better, baseLabel: usual?.label)
    }

    /// Strain, calories and steps: progress toward your usual full day while today is running, a normal comparison
    /// with your usual day once the day is over.
    @ViewBuilder private func dailyTotals(_ n: Night) -> some View {
        let strainUsual = Baselines.daily(.strain, before: n.date, nights: engine.nights, whoop: engine.whoopDays)
        let calUsual = Baselines.daily(.calories, before: n.date, nights: engine.nights, whoop: engine.whoopDays)
        let stepsUsual = Baselines.daily(.steps, before: n.date, nights: engine.nights, whoop: engine.whoopDays)
        let hrUsual = Baselines.daily(.avgHR, before: n.date, nights: engine.nights, whoop: engine.whoopDays)
        if inProgress {
            UsualDayProgress(icon: "bolt.heart", name: "Strain so far", value: live?.strain ?? n.dayStrain,
                             usual: strainUsual, unit: "", decimals: 1)
            UsualDayProgress(icon: "flame", name: "Calories so far", value: live?.calories ?? n.calories,
                             usual: calUsual, unit: "kcal")
            UsualDayProgress(icon: "figure.walk", name: "Steps so far", value: (live?.steps ?? n.steps).map(Double.init),
                             usual: stepsUsual, unit: "")
            // An average, not a total, but the day isn't over: shown next to your usual whole day, without a color.
            MetricCard(icon: "heart.text.square", name: "Average heart rate so far", value: live?.avgHR ?? n.avgHR,
                       unit: "bpm", base: hrUsual?.value, higherIsBetter: nil,
                       baseLabel: hrUsual.map { $0.longTerm ? "WHOOP whole-day avg" : "usual whole day" })
        } else {
            MetricCard(icon: "bolt.heart", name: "Day strain", value: n.dayStrain, unit: "", base: strainUsual?.value,
                       decimals: 1, higherIsBetter: nil, baseLabel: strainUsual?.label)
            MetricCard(icon: "flame", name: "Calories", value: n.calories, unit: "kcal", base: calUsual?.value,
                       higherIsBetter: nil, baseLabel: calUsual?.label)
            MetricCard(icon: "figure.walk", name: "Steps", value: n.steps.map(Double.init), unit: "",
                       base: stepsUsual?.value, higherIsBetter: true, baseLabel: stepsUsual?.label)
            MetricCard(icon: "heart.text.square", name: "Average heart rate", value: n.avgHR, unit: "bpm",
                       base: hrUsual?.value, higherIsBetter: false, baseLabel: hrUsual?.label)
        }
    }
}

extension Night {
    var sleepPerformanceOpt: Double? { sleepPerformance > 0 ? sleepPerformance : nil }
    var stepsD: Double? { steps.map(Double.init) }
}

// MARK: - pieces

struct StatusChip: View {
    @EnvironmentObject var link: BandLink
    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(link.status == .bluetoothOff || link.status == .searching ? Theme.yellow : Theme.green)
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(link.status.rawValue).font(.subheadline.weight(.semibold))
                Text(link.syncNote.isEmpty ? (link.lastSync.map { "Last sync " + $0.formatted(.relative(presentation: .named)) } ?? "")
                                           : link.syncNote)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if let hr = link.liveHR {
                Label("\(hr)", systemImage: "heart.fill").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.red)
                    .monospacedDigit()
            }
            if let b = link.battery {
                Label("\(b)%", systemImage: b > 20 ? "battery.75" : "battery.25").font(.subheadline).monospacedDigit()
            }
        }
        .padding(12)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
    }
}

struct Dial: View {
    let label: String
    let value: Double?
    let max: Double
    let unit: String
    let color: Color
    var decimals = 0
    var big = false

    var body: some View {
        let size: CGFloat = big ? 124 : 100
        let fraction = Swift.min(1, (value ?? 0) / max)
        VStack(spacing: 8) {
            ZStack {
                Circle().stroke(Theme.line, lineWidth: big ? 11 : 9)
                Circle()
                    .trim(from: 0, to: CGFloat(fraction))
                    .stroke(AngularGradient(colors: [color.opacity(0.55), color], center: .center,
                                            startAngle: .degrees(0), endAngle: .degrees(360 * fraction)),
                            style: StrokeStyle(lineWidth: big ? 11 : 9, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .shadow(color: color.opacity(0.45), radius: 6)
                    .animation(.easeOut(duration: 0.8), value: value)
                VStack(spacing: 0) {
                    Text(value.map { String(format: "%.\(decimals)f", $0) } ?? "–")
                        .font(.system(size: big ? 34 : 26, weight: .bold, design: .rounded)).monospacedDigit()
                    if !unit.isEmpty && value != nil {
                        Text(unit).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: size, height: size)
            Text(label.uppercased()).font(.caption.weight(.bold)).tracking(1).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }
}

struct MetricCard: View {
    let icon: String
    let name: String
    let value: Double?
    let unit: String
    let base: Double?
    var decimals = 0
    var signed = false
    let higherIsBetter: Bool?
    var note: String? = nil
    /// Where the usual value comes from ("30-day avg", "WHOOP avg"); shown before it.
    var baseLabel: String? = nil

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.title3).foregroundStyle(.secondary).frame(width: 28)
            Text(name.uppercased()).font(.footnote.weight(.bold)).tracking(0.8).foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(format(value) + (unit.isEmpty || value == nil ? "" : " " + unit))
                    .font(.title3.weight(.bold)).monospacedDigit()
                    .foregroundStyle(Theme.versusUsual(value, usual: base, higherIsBetter: higherIsBetter))
                if let base {
                    Text((baseLabel ?? "usual") + " " + format(base)).font(.caption).foregroundStyle(.secondary)
                        .monospacedDigit()
                } else if let note {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
            }
            arrow.frame(width: 12)
        }
        .padding(.horizontal, 14).padding(.vertical, 14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
    }

    private func format(_ v: Double?) -> String {
        guard let v else { return "–" }
        if v >= 1000 && !signed { return v.formatted(.number.precision(.fractionLength(0))) }
        return String(format: signed ? "%+.\(decimals)f" : "%.\(decimals)f", v)
    }

    @ViewBuilder private var arrow: some View {
        if let v = value, let b = base, abs(v - b) > 0.02 * Swift.max(abs(b), 1) {
            let up = v > b
            Image(systemName: up ? "arrowtriangle.up.fill" : "arrowtriangle.down.fill")
                .font(.system(size: 9))
                .foregroundStyle(higherIsBetter == nil ? Color.secondary : (up == higherIsBetter! ? Theme.green : Theme.yellow))
        } else {
            Circle().fill(Color.secondary.opacity(0.6)).frame(width: 5, height: 5)
        }
    }
}

/// One line of coaching from today's recovery, plus a bedtime suggestion.
struct InsightCard: View {
    let night: Night

    private var advice: (String, String) {
        guard let r = night.recovery else { return ("Calibrating", "A few more nights and your recovery score settles in.") }
        if r >= 67 { return ("Ready to perform", "Your body is well recovered. A good day for a hard workout.") }
        if r >= 34 { return ("Steady", "Moderately recovered. Train, but keep the hardest efforts short.") }
        return ("Take it easy", "Your body is under strain. Light activity, hydrate, and get to bed early tonight.")
    }

    private var bedtime: String? {
        let alarm = AlarmConfig.current
        let wake: Date
        if let next = alarm.nextFire() { wake = next }
        else {
            let w = Calendar.current.dateComponents([.hour, .minute], from: night.date)
            guard let t = Calendar.current.date(bySettingHour: w.hour ?? 7, minute: w.minute ?? 0, second: 0,
                                                 of: Date().addingTimeInterval(86_400)) else { return nil }
            wake = t
        }
        let need = night.sleepNeedMin > 0 ? night.sleepNeedMin : 480
        let bed = wake.addingTimeInterval(-(need / 0.93) * 60)       // asleep ≈ 93 % of time in bed
        return "For a full night (\(String(format: "%.1f", need / 60)) h needed), be in bed by "
            + bed.formatted(date: .omitted, time: .shortened) + "."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Circle().fill(Theme.recovery(night.recovery)).frame(width: 10, height: 10)
                Text(advice.0).font(.headline)
            }
            Text(advice.1).font(.subheadline).foregroundStyle(.secondary)
            if let bedtime { Text(bedtime).font(.subheadline) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
    }
}

struct AlarmChip: View {
    @EnvironmentObject var link: BandLink
    var body: some View {
        let a = AlarmConfig.current
        NavigationLink { AlarmView() } label: {
            HStack {
                Image(systemName: a.enabled ? "alarm.fill" : "alarm").foregroundStyle(a.enabled ? Theme.accent : .secondary)
                if a.enabled, let next = a.nextFire() {
                    Text("Band alarm " + next.formatted(.dateTime.weekday(.abbreviated).hour().minute()))
                    Text("· " + a.style.name + ", " + a.strength.name.lowercased()).foregroundStyle(.secondary)
                } else {
                    Text("Set a band alarm")
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }
            .font(.subheadline)
            .padding(12)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
    }
}

struct StressCard: View {
    let day: DayLive?
    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle().stroke(Theme.line, lineWidth: 6)
                Circle().trim(from: 0, to: CGFloat((day?.stressNow ?? 0) / 100))
                    .stroke(Stress.color(day?.stressNow), style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(day?.stressNow.map { String(format: "%.0f", $0) } ?? "–")
                    .font(.headline.weight(.bold)).monospacedDigit()
            }
            .frame(width: 54, height: 54)
            VStack(alignment: .leading, spacing: 3) {
                Text("STRESS · " + Stress.label(day?.stressNow).uppercased())
                    .font(.footnote.weight(.bold)).tracking(0.8).foregroundStyle(Stress.color(day?.stressNow))
                Text(day?.stressAverage.map { String(format: "Today's average %.0f", $0) } ?? "Needs a few still minutes of data")
                    .font(.subheadline)
                if let d = day, d.highStressMinutes > 0 {
                    Text("\(d.highStressMinutes) min in high stress today").font(.caption).foregroundStyle(.secondary)
                }
                Text(Stress.baselineLine()).font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
    }
}
