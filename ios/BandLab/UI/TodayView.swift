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

    /// The newest night ended more than a day ago (band dead, off the wrist or not synced): its numbers are still
    /// shown, but not as today's, and no advice for today is built on them.
    private var isStale: Bool {
        guard offset == 0, let n = night else { return false }
        return Date().timeIntervalSince(n.date) >= 24 * 3600
    }

    private var dayLabel: String {
        if offset > 0 { return "PAST DAY" }
        guard isStale, let n = night else { return "TODAY" }
        let cal = Calendar.current
        let days = max(1, cal.dateComponents([.day], from: cal.startOfDay(for: n.date), to: cal.startOfDay(for: Date())).day ?? 1)
        return "LAST RECORDED NIGHT · \(days) DAY\(days == 1 ? "" : "S") AGO"
    }

    private func note(_ icon: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundStyle(Theme.yellow)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.bold))
                Text(text).font(.footnote).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .cardStyle(tint: Theme.yellow)
    }

    private var staleCard: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "moon.zzz").foregroundStyle(Theme.yellow)
            VStack(alignment: .leading, spacing: 3) {
                Text("No newer night yet").font(.subheadline.weight(.bold))
                Text("Sleep and recovery below are from this older night. Wear the band charged tonight; a new night appears after the morning sync.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .cardStyle(tint: Theme.yellow)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    StatusChip()
                    AlertsStack()
                    if offset == 0 { RecordingWarning() }
                    dayPicker
                    heroRings
                    if offset == 0 { SleepImpactCard() }
                    if let n = night {
                        coaching(n)
                    }
                    SectionHeader("Key stats", trailing: "vs your usual")
                    KeyStatsGrid(night: night, live: live, inProgress: inProgress, showStress: offset == 0)
                    if let n = night {
                        details(n)
                    } else {
                        ContentUnavailableView("No nights yet", systemImage: "moon.zzz",
                                               description: Text("Wear the band tonight. Your first night appears after the morning sync."))
                        AlarmChip()
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
                .animation(.easeInOut(duration: 0.25), value: offset)
            }
            .screenBackground()
            .refreshable { link.syncNow(); engine.recompute() }
            .onAppear { Baselines.refreshDaytimeIfNeeded() }
            .navigationTitle("Today")
        }
    }

    // MARK: sections

    /// Sleep · Recovery · Strain, each tapping into its detail screen.
    private var heroRings: some View {
        HStack(alignment: .top, spacing: 4) {
            NavigationLink { SleepDetail(night: night, prior: prior) } label: {
                ScoreRing(value: night?.sleepPerformanceOpt, max: 100, label: "Sleep", unit: "%",
                          color: Theme.sleepPerformance(night?.sleepPerformanceOpt), size: 88, lineWidth: 9,
                          caption: sleepCaption)
            }
            NavigationLink { RecoveryDetail(night: night, prior: prior) } label: {
                ScoreRing(value: night?.recovery, max: 100, label: "Recovery", unit: "%",
                          color: Theme.recovery(night?.recovery), size: 106, lineWidth: 12,
                          caption: night?.hrv.map { String(format: "HRV %.0f ms", $0) })
            }
            NavigationLink { StrainDetail(night: night, prior: prior) } label: {
                ScoreRing(value: strainValue, max: 21, label: live == nil ? "Strain" : "Strain · live",
                          color: Theme.strain, decimals: 1, size: 88, lineWidth: 9,
                          caption: strainValue.map { _ in StrainScale.category(strainValue) })
            }
        }
        .buttonStyle(.plain)
        .padding(.vertical, 10)
    }

    private var strainValue: Double? { live?.strain ?? night?.dayStrain }

    private var sleepCaption: String? {
        guard let n = night, n.asleepMin > 0 else { return nil }
        return String(format: "%.1f h asleep", n.asleepMin / 60)
    }

    /// Coaching line, the extra insight cards and today's strain target.
    @ViewBuilder private func coaching(_ n: Night) -> some View {
        if isStale { staleCard } else { InsightCard(night: n) }
        if n.source == "hr" {
            note("heart.text.square", "Estimated from heart rate only",
                 "The band saved nothing itself this night, so sleep times are less exact and there are no sleep stages.")
        }
        InsightsStack(night: n)
        if let target = StrainScale.target(recovery: n.recovery), offset == 0, !isStale {
            SectionHeader("Strain target", info: .strain)
            StrainTargetBar(strain: live?.strain ?? 0, target: target)
        }
    }

    /// Everything below the key stats: stress, sleep, the day's totals and fitness.
    @ViewBuilder private func details(_ n: Night) -> some View {
        if offset == 0 {
            SectionHeader("Stress", info: .stress)
            StressCard(day: tracker.today)
        }
        sleepSection(n)
        SectionHeader(isStale && live != nil ? "Last 24 hours" : inProgress ? "Your day so far" : "Your day", info: .calories)
        // Every "usual" here is your daily average over the last 30 days (Baselines), band nights
        // first and imported WHOOP days to fill the gaps.
        dailyTotals(n)
        SectionHeader("Fitness", info: .vo2max)
        NavigationLink { VO2Detail() } label: {
            MetricCard(icon: "lungs.fill", name: "VO₂ max", value: Fitness.vo2(engine.nights)?.value,
                       unit: "", base: nil, higherIsBetter: nil,
                       note: Fitness.vo2(engine.nights).map { $0.category } ?? "tap for details")
        }
        .buttonStyle(.plain)
        if offset == 0 && !isStale { ForecastChip() }
        AlarmChip()
    }

    @ViewBuilder private func sleepSection(_ n: Night) -> some View {
        SectionHeader("Sleep", info: .sleepPerformance)
        nightly("moon", "Sleep performance", n.sleepPerformanceOpt, "%", .sleepPerformance, n, better: true)
        nightly("bed.double.fill", "Hours of sleep", n.asleepMin > 0 ? n.asleepMin / 60 : nil, "h",
                .sleepHours, n, decimals: 1, better: true)
        nightly("moon.zzz", "Deep sleep (estimate)", n.deepMin, "min", .deepMin, n, better: true)
        nightly("sparkles", "REM sleep (estimate)", n.remMin, "min", .remMin, n, better: true)
        nightly("bed.double", "Sleep efficiency", n.efficiency, "%", .efficiency, n, better: true)
        NapsCard(night: n)
    }

    private var dayPicker: some View {
        HStack {
            Button { offset = min(offset + 1, max(0, engine.nights.count - 1)) } label: { chevron("chevron.left") }
                .disabled(offset >= engine.nights.count - 1)
            Spacer()
            VStack(spacing: 1) {
                Text(dayLabel)
                    .font(.caption2.weight(.heavy)).tracking(1.4).foregroundStyle(Theme.secondaryText)
                Text(night.map { $0.date.formatted(.dateTime.weekday(.wide).month().day()) } ?? "–")
                    .font(.subheadline.weight(.bold))
            }
            Spacer()
            Button { offset = max(0, offset - 1) } label: { chevron("chevron.right") }
                .disabled(offset == 0)
        }
        .padding(.horizontal, 2)
    }

    private func chevron(_ name: String) -> some View {
        Image(systemName: name).font(.footnote.weight(.bold))
            .frame(width: 32, height: 32)
            .background(Theme.cardHigh, in: Circle())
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

/// Today's key numbers as compact tiles, each compared with your usual (Baselines). Shows "–" tiles while
/// there is no data so the layout never jumps.
struct KeyStatsGrid: View {
    let night: Night?
    let live: DayLive?
    /// The day after this night is still running: totals show progress toward your usual day.
    let inProgress: Bool
    /// Stress is only live for today.
    let showStress: Bool
    @EnvironmentObject var engine: Engine

    private let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]

    private func usual(_ m: Baselines.Nightly) -> Baselines.Usual? {
        guard let n = night else { return nil }
        return Baselines.nightly(m, before: n.date, nights: engine.nights, whoop: engine.whoopDays)
    }

    private func usualDay(_ m: Baselines.Daily) -> Baselines.Usual? {
        guard let n = night else { return nil }
        return Baselines.daily(m, before: n.date, nights: engine.nights, whoop: engine.whoopDays)
    }

    var body: some View {
        LazyVGrid(columns: columns, spacing: 10) {
            heartTiles
            dayTiles
            bodyTiles
        }
    }

    @ViewBuilder private var heartTiles: some View {
        StatTile(icon: "waveform.path.ecg", label: "HRV", value: night?.hrv, unit: "ms",
                 usual: usual(.hrv)?.value, higherIsBetter: true, tint: Theme.green, info: .hrv)
        StatTile(icon: "heart.fill", label: "Resting HR", value: night?.rhr, unit: "bpm",
                 usual: usual(.rhr)?.value, higherIsBetter: false, tint: Theme.red, info: .restingHR)
        StatTile(icon: "lungs.fill", label: "Breathing", value: night?.respRate, unit: "/min", decimals: 1,
                 usual: usual(.respRate)?.value, higherIsBetter: false, tint: Theme.sleep, info: .respiratoryRate)
    }

    @ViewBuilder private var dayTiles: some View {
        let cal = inProgress ? (live?.calories ?? night?.calories) : night?.calories
        let steps = inProgress ? (live?.steps ?? night?.steps) : night?.steps
        StatTile(icon: "flame.fill", label: inProgress ? "Calories so far" : "Calories", value: cal, unit: "kcal",
                 usual: usualDay(.calories)?.value, higherIsBetter: nil, progress: inProgress,
                 tint: .orange, info: .calories)
        StatTile(icon: "figure.walk", label: inProgress ? "Steps so far" : "Steps", value: steps.map(Double.init),
                 usual: usualDay(.steps)?.value, higherIsBetter: inProgress ? nil : true, progress: inProgress,
                 tint: Theme.accent, info: .steps)
        stressTile
    }

    private var stressTile: some View {
        let now = showStress ? live?.stressNow : nil
        let note = showStress ? (Baselines.daytimeReady == nil ? "learning your usual" : "–") : "live today only"
        return StatTile(icon: "brain.head.profile", label: "Stress now", value: now,
                        usual: showStress ? Baselines.daytimeReady?.stress : nil, higherIsBetter: false,
                        note: note, tint: Stress.color(now), info: .stress)
    }

    @ViewBuilder private var bodyTiles: some View {
        StatTile(icon: "thermometer.medium", label: "Skin temp", value: night?.skinTempC, unit: "°C", decimals: 1,
                 usual: usual(.skinTemp)?.value, higherIsBetter: nil, tint: .orange, deltaUnit: "°",
                 info: .skinTemp)
        StatTile(icon: "drop.fill", label: "Blood oxygen", value: night?.spo2, unit: "%", decimals: 1,
                 usual: usual(.spo2)?.value, higherIsBetter: true, note: "last night", tint: Theme.red,
                 deltaUnit: "%", info: .bloodOxygen)
    }
}

struct StatusChip: View {
    @EnvironmentObject var link: BandLink

    private var dotColor: Color {
        link.status == .bluetoothOff || link.status == .searching ? Theme.yellow : Theme.green
    }

    private var syncLine: String {
        link.syncNote.isEmpty ? (link.lastSync.map { "Last sync " + $0.formatted(.relative(presentation: .named)) } ?? " ")
                              : link.syncNote
    }

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(dotColor).frame(width: 8, height: 8)
                .shadow(color: dotColor.opacity(0.8), radius: 4)
            VStack(alignment: .leading, spacing: 1) {
                Text(link.status.rawValue).font(.subheadline.weight(.bold))
                Text(syncLine).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if let hr = link.liveHR {
                HStack(spacing: 4) {
                    Image(systemName: "heart.fill").symbolEffect(.pulse)
                    Text("\(hr)").contentTransition(.numericText()).animation(.snappy, value: hr)
                }
                .font(Theme.number(17, .heavy)).foregroundStyle(Theme.red).monospacedDigit()
            }
            if let b = link.battery {
                Label("\(b)%", systemImage: b > 20 ? "battery.75" : "battery.25")
                    .font(.subheadline.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(b > 20 ? Color.primary : Theme.red)
            }
        }
        .cardStyle(padding: 12)
    }
}

/// The original score dial, now drawn with the shared ScoreRing (detail screens and Live still use this API).
struct Dial: View {
    let label: String
    let value: Double?
    let max: Double
    let unit: String
    let color: Color
    var decimals = 0
    var big = false

    var body: some View {
        ScoreRing(value: value, max: max, label: label, unit: unit, color: color, decimals: decimals,
                  size: big ? 120 : 94, lineWidth: big ? 12 : 10)
    }
}

/// A full-width metric row: icon, name and usual on the left, big value and a vs-usual chip on the right.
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
            Image(systemName: icon).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.secondaryText)
                .frame(width: 34, height: 34)
                .background(Theme.cardHigh, in: Circle())
            nameColumn
            Spacer(minLength: 6)
            valueColumn
        }
        .cardStyle(padding: 12)
    }

    private var nameColumn: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name.uppercased()).font(.caption.weight(.heavy)).tracking(0.8).foregroundStyle(Theme.secondaryText)
                .lineLimit(2)
            if let base {
                Text((baseLabel ?? "usual") + " " + format(base) + (unit.isEmpty ? "" : " " + unit))
                    .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
            } else if let note {
                Text(note).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private var valueColumn: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(format(value))
                    .font(Theme.number(22, .heavy)).monospacedDigit()
                    .foregroundStyle(Theme.versusUsual(value, usual: base, higherIsBetter: higherIsBetter))
                    .contentTransition(.numericText())
                if !unit.isEmpty && value != nil {
                    Text(unit).font(.caption.weight(.bold)).foregroundStyle(.secondary)
                }
            }
            if base != nil {
                UsualChip(value: value, usual: base, higherIsBetter: higherIsBetter)
            }
        }
    }

    private func format(_ v: Double?) -> String {
        guard let v else { return "–" }
        if v >= 1000 && !signed { return v.formatted(.number.precision(.fractionLength(0))) }
        return String(format: signed ? "%+.\(decimals)f" : "%.\(decimals)f", v)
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
        let color = Theme.recovery(night.recovery)
        return HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Circle().fill(color).frame(width: 10, height: 10)
                        .shadow(color: color.opacity(0.8), radius: 4)
                    Text(advice.0).font(.headline.weight(.heavy))
                    Spacer(minLength: 0)
                    MetricInfoButton(.recovery).font(.caption)
                }
                Text(advice.1).font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let bedtime {
                    Label(bedtime, systemImage: "bed.double.fill").font(.footnote.weight(.medium))
                        .foregroundStyle(Theme.sleep)
                }
            }
        }
        .cardStyle()
    }
}

struct AlarmChip: View {
    @EnvironmentObject var link: BandLink
    var body: some View {
        let a = AlarmConfig.current
        NavigationLink { AlarmView() } label: {
            HStack(spacing: 10) {
                Image(systemName: a.enabled ? "alarm.fill" : "alarm")
                    .foregroundStyle(a.enabled ? Theme.accent : .secondary)
                    .frame(width: 34, height: 34)
                    .background(Theme.cardHigh, in: Circle())
                if a.enabled, let next = a.nextFire() {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Band alarm " + next.formatted(.dateTime.weekday(.abbreviated).hour().minute()))
                            .fontWeight(.semibold)
                        Text(a.style.name + ", " + a.strength.name.lowercased())
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text("Set a band alarm").fontWeight(.semibold)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.secondary)
            }
            .font(.subheadline)
            .cardStyle(padding: 12)
        }
        .buttonStyle(.plain)
    }
}

struct StressCard: View {
    let day: DayLive?

    private var color: Color { Stress.color(day?.stressNow) }

    var body: some View {
        HStack(spacing: 14) {
            gauge
            VStack(alignment: .leading, spacing: 3) {
                Text(Stress.label(day?.stressNow).uppercased())
                    .font(.caption.weight(.heavy)).tracking(1).foregroundStyle(color)
                Text(day?.stressAverage.map { String(format: "Today's average %.0f", $0) } ?? "Needs a few still minutes of data")
                    .font(.subheadline.weight(.semibold))
                if let d = day, d.highStressMinutes > 0 {
                    Text("\(d.highStressMinutes) min in high stress today").font(.caption).foregroundStyle(.secondary)
                }
                Text(Stress.baselineLine()).font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .cardStyle()
    }

    private var gauge: some View {
        ZStack {
            Circle().stroke(Theme.track, lineWidth: 7)
            Circle().trim(from: 0, to: CGFloat(min(1, (day?.stressNow ?? 0) / 100)))
                .stroke(color, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .shadow(color: color.opacity(0.6), radius: 5)
                .animation(.easeOut(duration: 0.8), value: day?.stressNow)
            Text(day?.stressNow.map { String(format: "%.0f", $0) } ?? "–")
                .font(Theme.number(20, .heavy)).monospacedDigit()
        }
        .frame(width: 60, height: 60)
    }
}

/// Shown while the band is worn but isn't saving data to its own memory.
struct RecordingWarning: View {
    @EnvironmentObject var link: BandLink

    var body: some View {
        if link.notRecording {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.yellow)
                VStack(alignment: .leading, spacing: 3) {
                    Text("The band isn't saving data").font(.subheadline.weight(.bold))
                    Text("Keep the phone near the band, also at night: the app records your heart rate itself and still makes a night from it. \(link.clockNote)")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .cardStyle(tint: Theme.yellow)
        }
    }
}
