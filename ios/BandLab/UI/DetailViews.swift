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
        Chart {
            ForEach(points) { p in
                LineMark(x: .value("Time", p.date), y: .value("bpm", p.hr))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(color)
            }
            if let p = picked {
                ScrubMarker(x: p.date, y: p.hr, text: ChartScrub.time(p.date) + String(format: " · %.0f bpm", p.hr),
                            color: color)
            }
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .chartScrub($scrubX)
        .frame(height: 170)
        .overlay { if points.isEmpty { ProgressView() } }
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

// MARK: - Recovery

struct RecoveryDetail: View {
    let night: Night?
    let prior: [Night]

    private func change(_ v: Double?, _ key: KeyPath<Night, Double?>) -> Double? {
        guard let v, let b = mean(prior.compactMap { $0[keyPath: key] }), b != 0 else { return nil }
        return (v - b) / b * 100
    }

    var body: some View {
        List {
            Section {
                HStack {
                    Spacer()
                    Dial(label: "Recovery", value: night?.recovery, max: 100, unit: "%",
                         color: Theme.recovery(night?.recovery), big: true)
                    Spacer()
                }
                .listRowBackground(Color.clear)
            }
            if let n = night {
                Section("What drove it (vs your last 30 nights)") {
                    contributor("Heart rate variability", n.hrv, "ms", change(n.hrv, \.hrv), higherIsBetter: true)
                    contributor("Resting heart rate", n.rhr, "bpm", change(n.rhr, \.rhr), higherIsBetter: false)
                    contributor("Sleep performance", n.sleepPerformance, "%", change(n.sleepPerformance, \.sleepPerformanceOpt),
                                higherIsBetter: true)
                    contributor("Respiratory rate", n.respRate, "/min", change(n.respRate, \.respRate), higherIsBetter: false,
                                decimals: 1)
                    if let d = n.skinTempDev {
                        Row(name: "Skin temperature", value: String(format: "%+.1f °C", d),
                            color: abs(d) < 0.5 ? Theme.green : abs(d) < 1 ? Theme.yellow : Theme.red)
                    }
                }
                if let c = Illness.check(n, prior: prior) {
                    let signs = n.illnessSigns ?? c.signs
                    Section("Early-warning signs (vs your last 30 nights)") {
                        if signs >= 2 {
                            VStack(alignment: .leading, spacing: 4) {
                                Label(Illness.title(signs), systemImage: "exclamationmark.triangle.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(signs >= 3 ? Theme.red : Theme.yellow)
                                Text(Illness.advice(signs)).font(.footnote).foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 2)
                        }
                        IllnessSigns(check: c)
                        Text("Skin temperature up ≥ 0.5 °C, resting heart rate up ≥ 3 bpm and breathing rate up ≥ 1 /min together can be an early sign your body is fighting something. A rule of thumb, not a diagnosis.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section {
                    Text("Recovery compares tonight's HRV and resting heart rate with your own recent baseline, adjusted for how well you slept. HRV well above your normal and a low resting heart rate mean your body has bounced back.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Recovery")
    }

    private func contributor(_ name: String, _ v: Double?, _ unit: String, _ pct: Double?, higherIsBetter: Bool,
                             decimals: Int = 0) -> some View {
        HStack {
            Text(name)
            Spacer()
            VStack(alignment: .trailing) {
                Text(v.map { String(format: "%.\(decimals)f %@", $0, unit) } ?? "–").fontWeight(.semibold).monospacedDigit()
                if let pct {
                    let good = higherIsBetter ? pct >= -3 : pct <= 3
                    let bad = higherIsBetter ? pct < -10 : pct > 10
                    Text(String(format: "%+.0f%% vs usual", pct)).font(.caption)
                        .foregroundStyle(good ? Theme.green : bad ? Theme.red : Theme.yellow)
                }
            }
        }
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
                Section {
                    HStack {
                        Spacer()
                        Dial(label: "Sleep performance", value: n.sleepPerformance, max: 100, unit: "%",
                             color: Theme.sleepPerformance(n.sleepPerformance), big: true)
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                }
                Section("Hours vs needed") {
                    VStack(alignment: .leading, spacing: 8) {
                        GeometryReader { g in
                            let frac = n.sleepNeedMin > 0 ? min(1, n.asleepMin / n.sleepNeedMin) : 0
                            ZStack(alignment: .leading) {
                                Capsule().fill(Theme.line)
                                Capsule().fill(Theme.sleepPerformance(n.sleepPerformance)).frame(width: g.size.width * frac)
                            }
                        }
                        .frame(height: 12)
                        HStack {
                            Text("Slept \(hours(n.asleepMin))").fontWeight(.semibold)
                            Spacer()
                            Text("Needed \(hours(n.sleepNeedMin))").foregroundStyle(.secondary)
                        }
                        .font(.subheadline)
                    }
                    .padding(.vertical, 4)
                }
                Section("Night") {
                    Row(name: "Fell asleep", value: hm(n.onset))
                    Row(name: "Woke up", value: hm(n.wake))
                    Row(name: "Time in bed", value: hours(n.inBedMin))
                    Row(name: "Sleep efficiency", value: n.efficiency.map { String(format: "%.0f%%", $0) } ?? "–",
                        color: Theme.versusUsual(n.efficiency, usual: 90, higherIsBetter: true))
                    Row(name: "Sleep debt", value: hours(max(0, n.sleepNeedMin - n.asleepMin)))
                    Row(name: "Respiratory rate", value: n.respRate.map { String(format: "%.1f /min", $0) } ?? "–")
                    Row(name: "Blood oxygen", value: n.spo2.map { String(format: "%.1f%%", $0) } ?? "–")
                    Row(name: "Skin temperature", value: skinText(n))
                }
                Section("Heart rate overnight") {
                    HRChart(points: series.points, color: Theme.sleep)
                }
                if let h = n.hypnogram, let start = n.hypnoStart {
                    Section("Sleep stages · estimate") {
                        HypnogramChart(segments: SleepStages.segments(h, start: start))
                            .padding(.vertical, 4)
                        StageBreakdown(night: n, prior: prior)
                        Text(StageStyle.note).font(.footnote).foregroundStyle(.secondary)
                    }
                } else {
                    Section {
                        Text("Sleep stages (an estimate) appear for nights scored with band data after this update.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if let last = RoomCheck.lastNight(nights: engine.nights.filter { $0.onset <= n.onset }, whoop: engine.whoopDays) {
                    Section("Room check") {
                        Text(RoomCheck.lastNightText(last.0, last.1)).font(.subheadline)
                        if let f = RoomCheck.finding(nights: engine.nights, whoop: engine.whoopDays) {
                            Text(RoomCheck.findingText(f)).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                if let checked = n.rhythmCheckedMin {
                    let irr = n.irregularMin ?? 0
                    Section("Heart rhythm") {
                        Row(name: "Checked while asleep", value: hours(checked))
                        Row(name: "Irregular rhythm", value: irr >= 1 ? String(format: "%.0f min", irr) : "None found",
                            color: irr >= 1 ? Theme.yellow : Theme.green)
                        Text(Rhythm.note).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if let readings = n.spo2Readings {
                    let dips = n.spo2Dips ?? 0
                    Section("Breathing dips") {
                        Row(name: "Blood-oxygen readings", value: "\(readings)")
                        Row(name: "Dips (< 90 % or 3+ below your median)", value: "\(dips)",
                            color: dips > 0 ? Theme.yellow : Theme.green)
                        Text(BreathingDips.note).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("No night yet")
            }
        }
        .navigationTitle("Sleep")
        .onAppear { if let n = night { series.load(from: n.onset, to: n.wake) } }
    }
}

// MARK: - Strain

struct StrainDetail: View {
    let night: Night?
    let prior: [Night]
    @StateObject private var series = SeriesLoader()
    @EnvironmentObject var engine: Engine
    @EnvironmentObject var tracker: DayTracker

    /// Detected workouts: live for the latest day, stored for earlier days.
    private var workouts: [Workout] {
        guard let n = night else { return [] }
        if n.onset == engine.nights.last?.onset, let today = tracker.today { return today.workouts }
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

    var body: some View {
        List {
            if let n = night {
                Section {
                    HStack {
                        Spacer()
                        Dial(label: "Day strain", value: n.dayStrain, max: 21, unit: "", color: Theme.strain, decimals: 1, big: true)
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                }
                Section {
                    Text(StrainScale.category(n.dayStrain)).font(.headline).foregroundStyle(Theme.strain)
                    Text(StrainScale.explanation).font(.footnote).foregroundStyle(.secondary)
                }
                Section("Day") {
                    Row(name: "Calories", value: n.calories.map { "\(Int($0)) kcal" } ?? "–")
                    Row(name: "Steps", value: n.steps.map { "\($0)" } ?? "–")
                    Row(name: "Average heart rate", value: n.avgHR.map { String(format: "%.0f bpm", $0) } ?? "–")
                    Row(name: "Peak heart rate", value: n.maxHR.map { String(format: "%.0f bpm", $0) } ?? "–")
                }
                Section("Heart rate") { HRChart(points: series.points, color: Theme.strain) }
                Section("Activities · detected automatically") {
                    if workouts.isEmpty {
                        Text("No workouts detected (10+ minutes mostly at 50 %+ of your heart-rate reserve).")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        ForEach(workouts) { w in
                            VStack(spacing: 6) {
                                WorkoutRow(workout: w)
                                WorkoutZones(zones: w.zoneMinutes)
                            }
                            .padding(.vertical, 2)
                        }
                        Text("Type is a guess from step rate and heart rate; strain and calories are estimates for that period.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if !zones.isEmpty {
                    Section("Time in heart-rate zones") {
                        let colors: [Color] = [.gray, .blue, .teal, Theme.green, Theme.yellow, Theme.red]
                        ForEach((1...5).reversed(), id: \.self) { i in
                            HStack {
                                Text("Zone \(i)").frame(width: 60, alignment: .leading)
                                GeometryReader { g in
                                    Capsule().fill(colors[i])
                                        .frame(width: max(4, g.size.width * zones[i] / max(1, zones.dropFirst().max() ?? 1)))
                                }
                                .frame(height: 10)
                                Text(hours(zones[i])).monospacedDigit().foregroundStyle(.secondary).frame(width: 50, alignment: .trailing)
                            }
                        }
                    }
                }
            } else {
                Text("No day yet")
            }
        }
        .navigationTitle("Strain")
        .onAppear {
            if let n = night {
                let end = Engine.shared.nights.first(where: { $0.onset > n.onset })?.onset ?? Int(Date().timeIntervalSince1970)
                series.load(from: n.onset, to: end)
            }
        }
    }
}

/// Skin temperature vs your usual: previous band nights when there are enough, else your WHOOP average.
private func skinText(_ n: Night) -> String {
    if let d = n.skinTempDev { return String(format: "%+.1f °C vs usual", d) }
    guard let t = n.skinTempC else { return "–" }
    let whoop = Engine.shared.whoopDays.suffix(60).compactMap(\.skinTemp)
    if !whoop.isEmpty {
        let avg = whoop.reduce(0, +) / Double(whoop.count)
        if abs(t - avg) < 3 { return String(format: "%.1f °C (%+.1f vs WHOOP avg)", t, t - avg) }
    }
    return String(format: "%.1f °C", t)
}
