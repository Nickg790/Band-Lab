import Charts
import SwiftUI

private func mean(_ v: [Double]) -> Double? { v.isEmpty ? nil : v.reduce(0, +) / Double(v.count) }

private func hm(_ unix: Int) -> String {
    Date(timeIntervalSince1970: TimeInterval(unix)).formatted(date: .omitted, time: .shortened)
}

/// A duration, never mistakable for a clock time: "4h 47m", "38m".
func durationText(_ min: Double) -> String {
    let m = Int(min.rounded())
    return m >= 60 ? String(format: "%dh %02dm", m / 60, m % 60) : "\(m)m"
}
private func hours(_ min: Double) -> String { durationText(min) }

struct HRPoint: Identifiable {
    let id = UUID()
    let date: Date
    let hr: Double
}

/// Loads a per-minute heart-rate series off the main thread.
final class SeriesLoader: ObservableObject {
    @Published var points: [HRPoint] = []
    func load(from: Int, to: Int) {
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Engine.minuteSeries(from: from, to: to).map { HRPoint(date: $0.date, hr: $0.hr) }
            DispatchQueue.main.async { self.points = p }
        }
    }
}

/// Per-minute heart-rate line; drag a thumb across it to read the exact bpm at a time ("03:14 · 51 bpm").
struct HRChart: View {
    let points: [HRPoint]
    var color: Color = Theme.red
    @State private var scrubX: Date?

    var body: some View {
        let picked = ChartScrub.nearest(points, to: scrubX) { $0.date }
        let lo = lowY, hi = highY
        Chart {
            ForEach(points) { p in
                AreaMark(x: .value("Time", p.date), yStart: .value("Base", lo), yEnd: .value("bpm", p.hr))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(LinearGradient(colors: [color.opacity(0.35), color.opacity(0.0)],
                                                    startPoint: .top, endPoint: .bottom))
                LineMark(x: .value("Time", p.date), y: .value("bpm", p.hr))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(color)
                    .lineStyle(StrokeStyle(lineWidth: 2))
            }
            if let p = picked {
                ScrubMarker(x: p.date, y: p.hr, text: ChartScrub.time(p.date) + String(format: " · %.0f bpm", p.hr),
                            color: color)
            }
        }
        .chartYScale(domain: lo...hi)
        .chartScrub($scrubX)
        .frame(height: 170)
        .padding(.top, 22)
        .overlay { if points.isEmpty { ProgressView() } }
    }

    /// The y range hugs the data (the area fill starts at the bottom of the range, not at zero).
    private var lowY: Double { ((points.map(\.hr).min() ?? 40) - 5).rounded(.down) }
    private var highY: Double { ((points.map(\.hr).max() ?? 100) + 5).rounded(.up) }
}

/// Lowest, average and highest of a heart-rate series as stat tiles.
private struct DetailHRSummary: View {
    let points: [HRPoint]
    var body: some View {
        let hr = points.map(\.hr)
        DetailStatRow(stats: [
            DetailStat(label: "Lowest", value: hr.min().map { String(format: "%.0f", $0) } ?? "–"),
            DetailStat(label: "Average", value: mean(hr).map { String(format: "%.0f", $0) } ?? "–"),
            DetailStat(label: "Highest", value: hr.max().map { String(format: "%.0f", $0) } ?? "–"),
        ])
    }
}

struct Row: View {
    let name: String
    let value: String
    var color: Color = .primary
    var body: some View {
        HStack { Text(name).foregroundStyle(.secondary); Spacer(); Text(value).fontWeight(.semibold).foregroundStyle(color).monospacedDigit() }
    }
}

/// A short grey explanatory paragraph.
private struct DetailNote: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
}

/// Skin temperature: green within ±0.5 °C of usual, yellow within ±1 °C, red beyond.
private func detailSkinColor(_ d: Double?) -> Color? {
    guard let d else { return nil }
    return abs(d) < 0.5 ? Theme.green : abs(d) < 1 ? Theme.yellow : Theme.red
}

/// Skin temperature and its usual: the previous band nights when there are enough (Night.skinTempDev), else the
/// usual from `Baselines` (WHOOP average) when it is on a comparable scale.
private func detailSkinUsual(_ n: Night, nights: [Night], whoop: [WhoopDay]) -> (value: Double, usual: Double?, label: String)? {
    guard let t = n.skinTempC else { return nil }
    if let d = n.skinTempDev { return (t, t - d, "usual") }
    if let u = Baselines.nightly(.skinTemp, before: n.date, nights: nights, whoop: whoop), abs(t - u.value) < 3 {
        return (t, u.value, u.label)
    }
    return (t, nil, "usual")
}

// MARK: - Recovery

struct RecoveryDetail: View {
    let night: Night?
    let prior: [Night]
    @EnvironmentObject var engine: Engine

    var body: some View {
        List {
            if let n = night {
                Section { hero(n) }.listRowBackground(Color.clear)
                Section { DetailRecoveryContributors(night: n) } header: {
                    SectionHeader("Contributors vs your usual", info: .recovery)
                }
                Section { trend(n) } header: { SectionHeader("Recovery trend", info: .recovery) }
                StandUpSection(night: n, prior: prior)
                if let c = Illness.check(n, prior: prior) {
                    Section { DetailIllnessCheckView(night: n, check: c) } header: {
                        SectionHeader("Illness check · vs your last 30 nights")
                    }
                }
                Section {
                    DetailNote("Recovery compares last night's HRV and resting heart rate with your own recent baseline, adjusted for how well you slept. HRV well above your normal and a low resting heart rate mean your body has bounced back.")
                }
                MetricInfoSection(.recovery)
                MetricInfoSection(.hrv)
            } else {
                Text("No night yet")
            }
        }
        .detailScreenStyle()
        .navigationTitle("Recovery")
    }

    private func hero(_ n: Night) -> some View {
        let r = n.recovery
        let verdict: String? = r.map { $0 >= 67 ? "Ready to push" : $0 >= 34 ? "Moderate day" : "Prioritise rest" }
        let usual = Baselines.nightly(.recovery, before: n.date, nights: engine.nights, whoop: engine.whoopDays)
        let caption = usual.map { String(format: "Your usual %.0f%% (%@)", $0.value, $0.label) }
        return DetailHero(title: "Recovery", value: r, max: 100, color: Theme.recovery(r), unit: "%",
                          verdict: verdict, caption: caption)
    }

    private func trend(_ n: Night) -> some View {
        let nights = engine.nights, whoop = engine.whoopDays
        return DetailTrendChart(
            points: { DetailTrend.nightly(.recovery, days: $0, upTo: n.date, nights: nights, whoop: whoop) },
            color: { Theme.recovery($0) },
            format: { String(format: "%.0f%%", $0) },
            yMax: 100)
    }
}

/// HRV, resting HR, breathing rate, sleep performance and skin temperature vs your usual.
private struct DetailRecoveryContributors: View {
    let night: Night
    @EnvironmentObject var engine: Engine

    private func usual(_ m: Baselines.Nightly) -> Baselines.Usual? {
        Baselines.nightly(m, before: night.date, nights: engine.nights, whoop: engine.whoopDays)
    }

    var body: some View {
        let hrv = usual(.hrv), rhr = usual(.rhr), resp = usual(.respRate), sp = usual(.sleepPerformance)
        DetailContributor(icon: "waveform.path.ecg", name: "Heart rate variability", value: night.hrv, usual: hrv?.value,
                          usualLabel: hrv?.label ?? "usual", unit: "ms")
        DetailContributor(icon: "heart.fill", name: "Resting heart rate", value: night.rhr, usual: rhr?.value,
                          usualLabel: rhr?.label ?? "usual", unit: "bpm", higherIsBetter: false)
        DetailContributor(icon: "lungs.fill", name: "Breathing rate", value: night.respRate, usual: resp?.value,
                          usualLabel: resp?.label ?? "usual", unit: "/min", decimals: 1, higherIsBetter: false)
        DetailContributor(icon: "bed.double.fill", name: "Sleep performance",
                          value: night.sleepPerformance > 0 ? night.sleepPerformance : nil, usual: sp?.value,
                          usualLabel: sp?.label ?? "usual", unit: "%")
        skin
    }

    @ViewBuilder private var skin: some View {
        if let s = detailSkinUsual(night, nights: engine.nights, whoop: engine.whoopDays) {
            DetailContributor(icon: "thermometer.medium", name: "Skin temperature", value: s.value, usual: s.usual,
                              usualLabel: s.label, unit: "°C", decimals: 1,
                              colorOverride: detailSkinColor(s.usual.map { s.value - $0 }) ?? .primary)
        }
    }
}

/// The three early-warning signs, with a warning banner when two or more are up.
private struct DetailIllnessCheckView: View {
    let night: Night
    let check: Illness.Check

    var body: some View {
        let signs = night.illnessSigns ?? check.signs
        if signs >= 2 {
            VStack(alignment: .leading, spacing: 4) {
                Label(Illness.title(signs), systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(signs >= 3 ? Theme.red : Theme.yellow)
                DetailNote(Illness.advice(signs))
            }
            .padding(.vertical, 2)
        } else {
            Label("No early-warning pattern last night", systemImage: "checkmark.shield.fill")
                .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.green)
        }
        IllnessSigns(check: check)
        DetailNote("Skin temperature up ≥ 0.5 °C, resting heart rate up ≥ 3 bpm and breathing rate up ≥ 1 /min together can be an early sign your body is fighting something. A rule of thumb, not a diagnosis.")
    }
}

// MARK: - Sleep

struct SleepDetail: View {
    let night: Night?
    let prior: [Night]
    @EnvironmentObject var engine: Engine
    @StateObject private var series = SeriesLoader()

    var body: some View {
        List {
            if let n = night {
                DetailSleepTopSections(night: n)
                DetailSleepStageSections(night: n, prior: prior)
                SleepBodySections(night: n, prior: prior)
                DetailSleepVitalSections(night: n, points: series.points)
                MetricInfoSection(.sleepPerformance)
            } else {
                Text("No night yet")
            }
        }
        .detailScreenStyle()
        .navigationTitle("Sleep")
        .onAppear { if let n = night { series.load(from: n.onset, to: n.wake) } }
    }
}

/// Hero ring, hours vs need with the need breakdown, the 7/30-day hours trend and bedtime consistency.
private struct DetailSleepTopSections: View {
    let night: Night
    @EnvironmentObject var engine: Engine

    var body: some View {
        let n = night
        Section { hero }.listRowBackground(Color.clear)
        Section { DetailSleepNeedView(night: n) } header: { SectionHeader("Hours vs needed", info: .sleepDebt) }
        Section { trend } header: { SectionHeader("Hours of sleep", info: .sleepPerformance) }
        Section { DetailSleepConsistencyView(night: n) } header: { SectionHeader("Consistency", info: .sleepConsistency) }
    }

    private var hero: some View {
        let n = night
        let p: Double? = n.sleepPerformance > 0 ? n.sleepPerformance : nil
        let verdict: String? = p.map { $0 >= 85 ? "Optimal" : $0 >= 70 ? "Sufficient" : "Poor" }
        return VStack(spacing: 14) {
            DetailHero(title: "Sleep performance", value: p, max: 100, color: Theme.sleepPerformance(p), unit: "%",
                       verdict: verdict,
                       caption: hm(n.onset) + " – " + hm(n.wake))
            DetailStatRow(stats: [
                DetailStat(label: "Asleep", value: hours(n.asleepMin)),
                DetailStat(label: "In bed", value: hours(n.inBedMin)),
                DetailStat(label: "Efficiency", value: n.efficiency.map { String(format: "%.0f%%", $0) } ?? "–",
                           color: Theme.versusUsual(n.efficiency, usual: 90, higherIsBetter: true)),
            ])
        }
    }

    private var trend: some View {
        let nights = engine.nights, whoop = engine.whoopDays, date = night.date
        let need = night.sleepNeedMin / 60
        return DetailTrendChart(
            points: { DetailTrend.nightly(.sleepHours, days: $0, upTo: date, nights: nights, whoop: whoop) },
            color: { need > 0 ? ($0 >= need * 0.85 ? Theme.green : $0 >= need * 0.7 ? Theme.yellow : Theme.red) : Theme.sleep },
            format: { durationText($0 * 60) })
    }
}

/// Slept vs needed, and what the need is made of (base need + recent strain + sleep debt).
private struct DetailSleepNeedView: View {
    let night: Night

    var body: some View {
        let n = night
        // Same parts as Engine.score: base need (learned, default 7h 45m) + half of the previous night's shortfall
        // (capped) + extra for the previous day's strain. The strain part is what's left after the other two.
        let base = UserDefaults.standard.double(forKey: "sleepBaselineMin").nonZeroValue ?? Engine.baseNeedMin
        let debt = debtMin
        let strain = max(0, n.sleepNeedMin - base - debt)
        let frac = n.sleepNeedMin > 0 ? n.asleepMin / n.sleepNeedMin : 0
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(hours(n.asleepMin)).font(Theme.number(30, .heavy)).monospacedDigit()
                Text("of " + hours(n.sleepNeedMin) + " needed").foregroundStyle(.secondary)
                Spacer()
                Text(String(format: "%.0f%%", frac * 100)).font(.headline).monospacedDigit()
                    .foregroundStyle(Theme.sleepPerformance(frac * 100))
            }
            DetailProgressBar(fraction: frac, color: Theme.sleepPerformance(frac * 100))
        }
        .padding(.vertical, 4)
        DetailLine(name: "Base need", value: hours(n.sleepNeedMin > 0 ? min(base, n.sleepNeedMin) : base))
        DetailLine(name: "+ Strain the day before", value: hours(strain))
        DetailLine(name: "+ Sleep debt", value: hours(debt), note: "half of the previous night's shortfall")
        DetailLine(name: "Short of need", value: hours(max(0, n.sleepNeedMin - n.asleepMin)),
                   color: n.asleepMin >= n.sleepNeedMin ? Theme.green : Theme.yellow)
    }

    /// The debt part of the need: half of the previous night's shortfall, capped at 128 min (as in the engine).
    private var debtMin: Double {
        let earlier = Engine.shared.nights.filter { $0.onset < night.onset && $0.isNap != true }
        guard let last = earlier.last else { return 0 }
        return min(128, max(0, 0.5 * (last.sleepNeedMin - last.asleepMin)))
    }
}

private extension Double {
    var nonZeroValue: Double? { self == 0 ? nil : self }
}

// MARK: Sleep consistency

/// Bedtime and wake time vs the previous 7 nights, with a 7-night chart.
private struct DetailSleepConsistencyView: View {
    let night: Night
    @State private var scrubX: Date?

    struct Span: Identifiable {
        var id: Int { onset }
        let onset: Int
        let day: Date
        let bed: Double      // minutes after 18:00 the evening before
        let wake: Double
    }

    /// Minutes after 18:00 (so a night from 23:00 to 07:00 is 300 → 780, with no wrap at midnight).
    static func offset(_ unix: Int) -> Double {
        let c = Calendar.current.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: TimeInterval(unix)))
        let m = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        return Double((m - 18 * 60 + 1440) % 1440)
    }

    static func clock(_ offset: Double) -> String {
        let start = Calendar.current.date(bySettingHour: 18, minute: 0, second: 0, of: Date()) ?? Date()
        return start.addingTimeInterval(offset * 60).formatted(date: .omitted, time: .shortened)
    }

    private var spans: [Span] {
        let all = Engine.shared.nights.filter { $0.onset <= night.onset && $0.isNap != true }.suffix(8)
        return all.map { Span(onset: $0.onset, day: Calendar.current.startOfDay(for: $0.date),
                              bed: Self.offset($0.onset), wake: Self.offset($0.wake)) }
    }

    var body: some View {
        let s = spans
        let previous = s.dropLast()
        let bedUsual = mean(previous.map(\.bed)), wakeUsual = mean(previous.map(\.wake))
        let me = s.last
        line("Bedtime", me?.bed, bedUsual)
        line("Wake time", me?.wake, wakeUsual)
        if s.count >= 2 { chart(s) }
        DetailNote("Going to bed and waking up within about 30 minutes of your usual times helps your body clock and recovery. Compared with your previous 7 nights.")
    }

    private func line(_ name: String, _ v: Double?, _ usual: Double?) -> some View {
        let d = (v ?? 0) - (usual ?? 0)
        let color: Color = usual == nil ? .primary : abs(d) < 30 ? Theme.green : abs(d) < 60 ? Theme.yellow : Theme.red
        let note: String? = usual.map {
            "usual " + Self.clock($0) + (abs(d) < 5 ? " · on time" : " · " + durationText(abs(d)) + (d > 0 ? " later" : " earlier"))
        }
        return DetailLine(name: name, value: v.map { Self.clock($0) } ?? "–", note: note, color: color)
    }

    private func chart(_ s: [Span]) -> some View {
        let picked = ChartScrub.nearest(s, to: scrubX) { $0.day }
        return Chart {
            ForEach(s) { p in
                BarMark(x: .value("Night", p.day, unit: .day), yStart: .value("Bed", p.bed), yEnd: .value("Wake", p.wake),
                        width: .ratio(0.45))
                    .foregroundStyle(Theme.sleep.gradient)
                    .cornerRadius(4)
            }
            if let p = picked {
                ScrubMarker(x: p.day, y: Optional<Double>.none,
                            text: ChartScrub.day(p.day) + " · " + Self.clock(p.bed) + "–" + Self.clock(p.wake), color: Theme.sleep)
            }
        }
        .chartYScale(domain: .automatic(includesZero: false, reversed: true))
        .chartYAxis {
            AxisMarks(values: .stride(by: 120)) { v in
                AxisGridLine()
                AxisValueLabel { Text(Self.clock(v.as(Double.self) ?? 0)) }
            }
        }
        .chartXAxis { AxisMarks(values: .stride(by: .day)) { _ in AxisValueLabel(format: .dateTime.weekday(.narrow)) } }
        .chartScrub($scrubX)
        .frame(height: 170)
        .padding(.top, 22)
    }
}

// MARK: Sleep stages

private struct DetailSleepStageSections: View {
    let night: Night
    let prior: [Night]

    var body: some View {
        let n = night
        if let h = n.hypnogram, let start = n.hypnoStart {
            let segments = SleepStages.segments(h, start: start)
            Section {
                HypnogramChart(segments: segments).padding(.vertical, 4)
                StageBreakdown(night: n, prior: prior)
                DetailNote(StageStyle.note)
            } header: { SectionHeader("Sleep stages · estimate", info: .sleepStages) }
            Section { DetailSleepDisturbances(night: n, segments: segments) } header: {
                SectionHeader("Disturbances · estimate", info: .sleepEfficiency)
            }
        } else {
            Section {
                DetailNote("Sleep stages (an estimate) appear for nights scored with band data after this update.")
            } header: { SectionHeader("Sleep stages", info: .sleepStages) }
        }
    }
}

/// Wake-ups during the night (awake runs between the first and last sleep) and total awake time.
private struct DetailSleepDisturbances: View {
    let night: Night
    let segments: [SleepStages.Segment]

    var body: some View {
        let first = segments.firstIndex { $0.stage != 0 }
        let last = segments.lastIndex { $0.stage != 0 }
        let inside: [SleepStages.Segment] = {
            guard let first, let last, first < last else { return [] }
            return segments[first...last].filter { $0.stage == 0 }
        }()
        let longest = inside.map { $0.end.timeIntervalSince($0.start) / 60 }.max() ?? 0
        let awake = night.awakeMin ?? max(0, night.inBedMin - night.asleepMin)
        let usualAwake = Baselines.nightly(.awakeMin, before: night.date)
        DetailStatRow(stats: [
            DetailStat(label: "Wake-ups", value: "\(inside.count)"),
            DetailStat(label: "Awake", value: hours(awake),
                       color: Theme.versusUsual(awake, usual: usualAwake?.value, higherIsBetter: false)),
            DetailStat(label: "Longest", value: hours(longest)),
        ])
        if let u = usualAwake {
            DetailNote("Your usual awake time is " + hours(u.value) + " (" + u.label + "). Brief wake-ups are normal; most you won't remember.")
        }
    }
}

// MARK: Sleep vitals

/// Overnight heart rate, breathing, blood oxygen, heart rhythm, skin temperature and the room check.
private struct DetailSleepVitalSections: View {
    let night: Night
    let points: [HRPoint]
    @EnvironmentObject var engine: Engine

    private func usual(_ m: Baselines.Nightly) -> Baselines.Usual? {
        Baselines.nightly(m, before: night.date, nights: engine.nights, whoop: engine.whoopDays)
    }

    var body: some View {
        let n = night
        Section {
            HRChart(points: points, color: Theme.sleep)
            DetailHRSummary(points: points)
        } header: { SectionHeader("Heart rate overnight", info: .heartRate) }
        Section { vitals } header: { SectionHeader("Vitals vs your usual", info: .respiratoryRate) }
        Section { DetailSleepOxygenView(night: n, usual: usual(.spo2)) } header: { SectionHeader("Blood oxygen", info: .bloodOxygen) }
        if let checked = n.rhythmCheckedMin {
            let irr = n.irregularMin ?? 0
            Section {
                Row(name: "Checked while asleep", value: hours(checked))
                Row(name: "Irregular rhythm", value: irr >= 1 ? durationText(irr) : "None found",
                    color: irr >= 1 ? Theme.yellow : Theme.green)
                DetailNote(Rhythm.note)
            } header: { SectionHeader("Heart rhythm", info: .heartRhythm) }
        }
        room
    }

    @ViewBuilder private var vitals: some View {
        let n = night
        let resp = usual(.respRate)
        DetailContributor(icon: "lungs.fill", name: "Breathing rate", value: n.respRate, usual: resp?.value,
                          usualLabel: resp?.label ?? "usual", unit: "/min", decimals: 1, higherIsBetter: false)
        if let s = detailSkinUsual(n, nights: engine.nights, whoop: engine.whoopDays) {
            DetailContributor(icon: "thermometer.medium", name: "Skin temperature", value: s.value, usual: s.usual,
                              usualLabel: s.label, unit: "°C", decimals: 1,
                              colorOverride: detailSkinColor(s.usual.map { s.value - $0 }) ?? .primary)
        }
        let rhr = usual(.rhr)
        DetailContributor(icon: "heart.fill", name: "Resting heart rate", value: n.rhr, usual: rhr?.value,
                          usualLabel: rhr?.label ?? "usual", unit: "bpm", higherIsBetter: false)
    }

    @ViewBuilder private var room: some View {
        let n = night
        if let last = RoomCheck.lastNight(nights: engine.nights.filter { $0.onset <= n.onset }, whoop: engine.whoopDays) {
            Section {
                Text(RoomCheck.lastNightText(last.0, last.1)).font(.subheadline)
                if let f = RoomCheck.finding(nights: engine.nights, whoop: engine.whoopDays) {
                    DetailNote(RoomCheck.findingText(f))
                }
            } header: { SectionHeader("Room check", info: .skinTemp) }
        }
    }
}

/// Average blood oxygen vs usual, number of readings and dips.
private struct DetailSleepOxygenView: View {
    let night: Night
    let usual: Baselines.Usual?

    var body: some View {
        let n = night
        DetailContributor(icon: "drop.fill", name: "Average blood oxygen", value: n.spo2, usual: usual?.value,
                          usualLabel: usual?.label ?? "usual", unit: "%", decimals: 1)
        if let readings = n.spo2Readings {
            let dips = n.spo2Dips ?? 0
            DetailStatRow(stats: [
                DetailStat(label: "Readings", value: "\(readings)"),
                DetailStat(label: "Dips", value: "\(dips)", color: dips > 0 ? Theme.yellow : Theme.green),
            ])
            DetailNote("A dip is a reading under 90 % or 3+ points below your median that night. " + BreathingDips.note)
        } else {
            DetailNote("Individual overnight readings appear for nights scored with band data.")
        }
    }
}

// MARK: - Strain

struct StrainDetail: View {
    let night: Night?
    let prior: [Night]
    @StateObject private var series = SeriesLoader()
    @EnvironmentObject var engine: Engine
    @EnvironmentObject var tracker: DayTracker

    /// The latest night's day is still running: live values from the tracker, progress instead of a verdict.
    private var isToday: Bool { night != nil && night?.onset == engine.nights.last?.onset }

    /// Detected workouts: live for the latest day, stored for earlier days.
    private var workouts: [Workout] {
        guard let n = night else { return [] }
        if isToday, let today = tracker.today { return today.workouts }
        return n.workouts ?? []
    }

    private var zones: [Double] {
        guard !series.points.isEmpty else { return [] }
        let p = Profile.current
        let rest = night?.rhr ?? 55
        var z = [Double](repeating: 0, count: 6)
        for pt in series.points {
            let pct = (pt.hr - rest) / (p.effectiveMaxHR - rest) * 100
            z[[40.0, 60, 70, 80, 90].filter { pct >= $0 }.count] += 1
        }
        return z
    }

    private var strain: Double? { isToday ? (tracker.today?.strain ?? night?.dayStrain) : night?.dayStrain }

    var body: some View {
        List {
            if let n = night {
                Section { DetailStrainHero(night: n, strain: strain, isToday: isToday) }.listRowBackground(Color.clear)
                Section { DetailStrainDayTotals(night: n, isToday: isToday) } header: {
                    SectionHeader(isToday ? "Today so far vs your usual day" : "Day vs your usual day", info: .calories)
                }
                Section { trend(n) } header: { SectionHeader("Strain trend", info: .strain) }
                Section {
                    HRChart(points: series.points, color: Theme.strain)
                    DetailHRSummary(points: series.points)
                } header: { SectionHeader("Heart rate", info: .heartRate) }
                if !zones.isEmpty {
                    Section { DetailZoneList(minutes: zones) } header: { SectionHeader("Time in heart-rate zones", info: .heartZones) }
                }
                Section { DetailStrainWorkouts(workouts: workouts) } header: {
                    SectionHeader("Activities · detected automatically")
                }
                Section { DetailNote(StrainScale.explanation) }
                MetricInfoSection(.strain)
            } else {
                Text("No day yet")
            }
        }
        .detailScreenStyle()
        .navigationTitle("Strain")
        .onAppear {
            if let n = night {
                let end = Engine.shared.nights.first(where: { $0.onset > n.onset })?.onset ?? Int(Date().timeIntervalSince1970)
                series.load(from: n.onset, to: end)
            }
        }
    }

    private func trend(_ n: Night) -> some View {
        let nights = engine.nights, whoop = engine.whoopDays
        return DetailTrendChart(
            points: { DetailTrend.series(days: $0, upTo: n.date, nights: nights, whoop: whoop,
                                         band: { $0.dayStrain }, fromWhoop: { $0.strain }) },
            color: { _ in Theme.strain },
            format: { String(format: "%.1f", $0) },
            yMax: 21)
    }
}

/// Strain ring, its band, and where it sits against the target from that morning's recovery.
private struct DetailStrainHero: View {
    let night: Night
    let strain: Double?
    let isToday: Bool

    var body: some View {
        let target = StrainScale.target(recovery: night.recovery)
        VStack(spacing: 14) {
            DetailHero(title: isToday ? "Strain so far" : "Day strain", value: strain, max: 21, color: Theme.strain,
                       decimals: 1, verdict: StrainScale.category(strain),
                       caption: night.recovery.map { String(format: "Recovery that morning %.0f%%", $0) })
            if let target {
                StrainTargetBar(strain: strain ?? 0, target: target)
            } else {
                DetailNote("A strain target appears once that morning has a recovery score.")
            }
        }
    }
}

/// Calories, steps and average / peak heart rate vs your usual full day.
private struct DetailStrainDayTotals: View {
    let night: Night
    let isToday: Bool
    @EnvironmentObject var engine: Engine
    @EnvironmentObject var tracker: DayTracker

    private func usual(_ m: Baselines.Daily) -> Baselines.Usual? {
        Baselines.daily(m, before: night.date, nights: engine.nights, whoop: engine.whoopDays)
    }

    var body: some View {
        let live = isToday ? tracker.today : nil
        // While the day runs, totals are neutral (progress toward your usual day), not a verdict on a partial day.
        let verdict: Bool? = isToday ? nil : true
        let cal = usual(.calories), steps = usual(.steps), avg = usual(.avgHR), peak = usual(.maxHR)
        DetailContributor(icon: "flame.fill", name: "Calories", value: live?.calories ?? night.calories, usual: cal?.value,
                          usualLabel: cal?.label ?? "usual", unit: "kcal", higherIsBetter: verdict)
        DetailContributor(icon: "figure.walk", name: "Steps", value: (live?.steps ?? night.steps).map(Double.init),
                          usual: steps?.value, usualLabel: steps?.label ?? "usual", higherIsBetter: verdict)
        DetailContributor(icon: "heart", name: "Average heart rate", value: live?.avgHR ?? night.avgHR, usual: avg?.value,
                          usualLabel: avg?.label ?? "usual", unit: "bpm", higherIsBetter: nil)
        DetailContributor(icon: "heart.fill", name: "Peak heart rate", value: live?.maxHR ?? night.maxHR, usual: peak?.value,
                          usualLabel: peak?.label ?? "usual", unit: "bpm", higherIsBetter: nil)
        if isToday { DetailNote("Today is still running, so these show how far you are toward your usual full day.") }
    }
}

/// Zones 1-5: time, share of the recorded day and the % of heart-rate reserve each zone covers.
private struct DetailZoneList: View {
    let minutes: [Double]
    private let colors: [Color] = [.gray, .blue, .teal, Theme.green, Theme.yellow, Theme.red]
    private let ranges = ["", "40–60 %", "60–70 %", "70–80 %", "80–90 %", "90–100 %"]

    var body: some View {
        let total = max(1, minutes.reduce(0, +))
        let top = max(1, minutes.dropFirst().max() ?? 1)
        ForEach((1...5).reversed(), id: \.self) { i in
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Zone \(i)").font(.subheadline.weight(.semibold))
                    Text(ranges[i]).font(.caption2).foregroundStyle(.secondary)
                }
                .frame(width: 66, alignment: .leading)
                DetailProgressBar(fraction: minutes[i] / top, color: colors[i], height: 10)
                VStack(alignment: .trailing, spacing: 0) {
                    Text(durationText(minutes[i])).font(.subheadline.weight(.semibold)).monospacedDigit()
                    Text(String(format: "%.0f%%", minutes[i] / total * 100)).font(.caption2).foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .frame(width: 62, alignment: .trailing)
            }
        }
        DetailNote("Zones are % of your heart-rate reserve (between resting and max heart rate). Zone 2–3 builds endurance; 4–5 is hard effort.")
    }
}

private struct DetailStrainWorkouts: View {
    let workouts: [Workout]

    var body: some View {
        if workouts.isEmpty {
            DetailNote("No workouts detected (10+ minutes mostly at 50 %+ of your heart-rate reserve).")
        } else {
            let total = workouts.reduce(0) { $0 + $1.durationMin }
            DetailStatRow(stats: [
                DetailStat(label: "Workouts", value: "\(workouts.count)"),
                DetailStat(label: "Time", value: durationText(total)),
                DetailStat(label: "Top strain", value: String(format: "%.1f", workouts.map(\.strain).max() ?? 0),
                           color: Theme.strain),
            ])
            ForEach(workouts) { w in
                VStack(spacing: 6) {
                    WorkoutRow(workout: w)
                    WorkoutZones(zones: w.zoneMinutes)
                }
                .padding(.vertical, 2)
            }
            DetailNote("Type is a guess from step rate and heart rate; strain and calories are estimates for that period.")
        }
    }
}
