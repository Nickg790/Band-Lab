import Charts
import SwiftUI

/// Shared pieces for the insights features: hypnogram, stage breakdown, workout rows, illness signs.

enum StageStyle {
    static func color(_ stage: Int) -> Color {
        switch stage {
        case 0: return Color(white: 0.75)                            // awake
        case 2: return Color(red: 0.42, green: 0.30, blue: 0.85)    // deep
        case 3: return Color(red: 0.20, green: 0.78, blue: 0.85)    // REM
        default: return Theme.sleep                                  // light
        }
    }

    static let note = "Estimated from heart rate, heart rate variability and movement — not a sleep-lab measurement. "
        + "The thresholds were tuned so that on average the stages match your long-term WHOOP split "
        + String(format: "(light %.0f %%, deep %.0f %%, REM %.0f %% of sleep); ",
                 SleepStages.whoopLight * 100, SleepStages.whoopDeep * 100, SleepStages.whoopREM * 100)
        + "single nights are rough estimates."
}

/// Hypnogram: one bar per stage run, Awake on top, Deep at the bottom.
/// Drag a thumb across it to read the stage at a time ("03:14 · Deep").
struct HypnogramChart: View {
    let segments: [SleepStages.Segment]
    @State private var scrubX: Date?

    /// The stage run under the finger (or the closest one when the finger is past either end).
    private func segment(at x: Date) -> SleepStages.Segment? {
        segments.first { $0.start <= x && x < $0.end }
            ?? ChartScrub.nearest(segments, to: x) { $0.start <= x ? $0.end : $0.start }
    }

    var body: some View {
        let picked = scrubX.flatMap { segment(at: $0) }
        Chart {
            ForEach(segments) { s in
                RectangleMark(xStart: .value("Start", s.start), xEnd: .value("End", s.end),
                              y: .value("Stage", s.name), height: 18)
                    .foregroundStyle(StageStyle.color(s.stage).gradient)
                    .cornerRadius(3)
            }
            if let s = picked, let x = scrubX {
                // The time is where the finger is (clamped to the night); the stage is the run covering it.
                let t = min(max(x, s.start), s.end)
                ScrubMarker(x: t, y: s.name, text: ChartScrub.time(t) + " · " + s.name, color: StageStyle.color(s.stage))
            }
        }
        .chartYScale(domain: ["Awake", "REM", "Light", "Deep"])
        .chartXAxis {
            AxisMarks(values: .stride(by: .hour)) { _ in
                AxisGridLine()
                AxisValueLabel(format: .dateTime.hour())
            }
        }
        .frame(height: 160)
        .padding(.top, 22)      // room for the scrub bubble
    }
}

/// Your long-term WHOOP stage split (average minutes and share of sleep), from the imported WHOOP days that
/// carry stage data. nil when there are none.
struct DetailStageAverage {
    var light: Double, deep: Double, rem: Double, asleep: Double

    static func whoop(_ days: [WhoopDay]) -> DetailStageAverage? {
        let d = days.filter { $0.lightMin != nil && $0.deepMin != nil && $0.remMin != nil && ($0.asleepMin ?? 0) > 0 }
        guard !d.isEmpty else { return nil }
        let n = Double(d.count)
        func avg(_ f: (WhoopDay) -> Double?) -> Double { d.reduce(0) { $0 + (f($1) ?? 0) } / n }
        return DetailStageAverage(light: avg(\.lightMin), deep: avg(\.deepMin), rem: avg(\.remMin), asleep: avg(\.asleepMin))
    }

    func minutes(_ stage: Int) -> Double? {
        switch stage {
        case 1: return light
        case 2: return deep
        case 3: return rem
        default: return nil
        }
    }
}

/// Minutes and shares per stage vs your WHOOP average, plus restorative sleep (deep + REM) vs the usual.
struct StageBreakdown: View {
    let night: Night
    let prior: [Night]

    var body: some View {
        let asleep = max(1, night.asleepMin)
        let avg = DetailStageAverage.whoop(Engine.shared.whoopDays)
        VStack(spacing: 14) {
            DetailStageLine(stage: 3, minutes: night.remMin, asleep: asleep, average: avg)
            DetailStageLine(stage: 2, minutes: night.deepMin, asleep: asleep, average: avg)
            DetailStageLine(stage: 1, minutes: night.lightMin, asleep: asleep, average: avg)
            DetailStageLine(stage: 0, minutes: night.awakeMin, asleep: asleep, average: nil)
            restorative
            if avg == nil {
                Text("Import your WHOOP history to compare each stage with your long-term average.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private var restorative: some View {
        if let r = night.restorativePct {
            let usual = prior.compactMap(\.restorativePct)
            let base = usual.isEmpty ? nil : usual.reduce(0, +) / Double(usual.count)
            HStack {
                Text("Restorative (deep + REM)").font(.subheadline.weight(.semibold))
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    Text(String(format: "%.0f%%", r)).font(.system(.title3, design: .rounded).weight(.bold)).monospacedDigit()
                        .foregroundStyle(Theme.versusUsual(r, usual: base, higherIsBetter: true))
                    if let base { Text(String(format: "usual %.0f%%", base)).font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
    }
}

/// One stage: dot, name, duration and share, a bar of the share, and your WHOOP average for comparison.
struct DetailStageLine: View {
    let stage: Int
    let minutes: Double?
    let asleep: Double
    let average: DetailStageAverage?

    var body: some View {
        let color = StageStyle.color(stage)
        // Awake is shown as time only (its share of sleep isn't meaningful).
        let share: Double? = stage == 0 ? nil : minutes.map { $0 / asleep * 100 }
        let avgMin = average?.minutes(stage)
        let avgShare: Double? = avgMin.flatMap { m in average.map { m / max(1, $0.asleep) * 100 } }
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Circle().fill(color).frame(width: 9, height: 9).shadow(color: color.opacity(0.8), radius: 3)
                Text(SleepStages.name(stage)).font(.subheadline.weight(.semibold))
                Spacer()
                Text(minutes.map { durationText($0) } ?? "–").font(.system(.headline, design: .rounded)).monospacedDigit()
                Text(share.map { String(format: "%.0f%%", $0) } ?? "")
                    .font(.subheadline).foregroundStyle(.secondary).monospacedDigit().frame(width: 44, alignment: .trailing)
            }
            if let share {
                DetailProgressBar(fraction: share / 60, color: color, height: 6)
            }
            if let avgMin, let avgShare {
                HStack {
                    Text("WHOOP avg " + durationText(avgMin) + String(format: " · %.0f%%", avgShare))
                    Spacer()
                    if let m = minutes {
                        let d = m - avgMin
                        Text((d >= 0 ? "+" : "−") + durationText(abs(d))).fontWeight(.semibold)
                    }
                }
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }
}

/// One detected workout.
struct WorkoutRow: View {
    let workout: Workout

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: workout.icon).font(.title3).foregroundStyle(Theme.strain).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(workout.kind).font(.subheadline.weight(.semibold))
                Text(workout.startDate.formatted(date: .omitted, time: .shortened)
                     + String(format: " · %.0f min · avg %.0f, max %.0f bpm", workout.durationMin, workout.avgHR, workout.maxHR))
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(String(format: "%.1f", workout.strain)).font(.headline).monospacedDigit().foregroundStyle(Theme.strain)
                Text(workout.calories.map { "\(Int($0)) kcal" } ?? "").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Minutes per heart-rate zone of one workout, as a small stacked bar.
struct WorkoutZones: View {
    let zones: [Double]
    private let colors: [Color] = [.gray, .blue, .teal, Theme.green, Theme.yellow, Theme.red]

    var body: some View {
        GeometryReader { g in
            let total = max(1, zones.reduce(0, +))
            HStack(spacing: 1) {
                ForEach(zones.indices, id: \.self) { i in
                    if zones[i] > 0 { colors[i].frame(width: g.size.width * zones[i] / total) }
                }
            }
        }
        .frame(height: 6)
        .clipShape(Capsule())
    }
}

/// The three illness early-warning signs, each against its threshold.
struct IllnessSigns: View {
    let check: Illness.Check

    var body: some View {
        sign("Skin temperature", check.tempDev, "%+.1f °C", Illness.tempRise)
        sign("Resting heart rate", check.rhrDelta, "%+.1f bpm", Illness.rhrRise)
        sign("Respiratory rate", check.respDelta, "%+.1f /min", Illness.respRise)
    }

    private func sign(_ name: String, _ v: Double?, _ format: String, _ limit: Double) -> some View {
        HStack {
            Text(name).foregroundStyle(.secondary)
            Spacer()
            if let v {
                Text(String(format: format, v)).fontWeight(.semibold).monospacedDigit()
                    .foregroundStyle(v >= limit ? Theme.red : Theme.green)
                Text(String(format: "limit +%g", limit)).font(.caption).foregroundStyle(.secondary)
            } else {
                Text("–").foregroundStyle(.secondary)
            }
        }
    }
}
