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
                              y: .value("Stage", s.name), height: 16)
                    .foregroundStyle(StageStyle.color(s.stage))
                    .cornerRadius(2)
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
        .frame(height: 150)
    }
}

/// Minutes and shares per stage, plus restorative sleep (deep + REM) vs the usual.
struct StageBreakdown: View {
    let night: Night
    let prior: [Night]

    private func hm(_ min: Double) -> String { String(format: "%d:%02d", Int(min) / 60, Int(min) % 60) }

    var body: some View {
        let asleep = max(1, night.asleepMin)
        VStack(spacing: 8) {
            line(3, night.remMin, share: night.remMin.map { $0 / asleep * 100 })
            line(1, night.lightMin, share: night.lightMin.map { $0 / asleep * 100 })
            line(2, night.deepMin, share: night.deepMin.map { $0 / asleep * 100 })
            line(0, night.awakeMin, share: nil)
            if let r = night.restorativePct {
                let usual = prior.compactMap(\.restorativePct)
                let base = usual.isEmpty ? nil : usual.reduce(0, +) / Double(usual.count)
                HStack {
                    Text("Restorative (deep + REM)").foregroundStyle(.secondary)
                    Spacer()
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(String(format: "%.0f%%", r)).fontWeight(.semibold).monospacedDigit()
                            .foregroundStyle(Theme.versusUsual(r, usual: base, higherIsBetter: true))
                        if let base { Text(String(format: "usual %.0f%%", base)).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
        }
    }

    private func line(_ stage: Int, _ minutes: Double?, share: Double?) -> some View {
        HStack {
            Circle().fill(StageStyle.color(stage)).frame(width: 8, height: 8)
            Text(SleepStages.name(stage))
            Spacer()
            Text(minutes.map { hm($0) } ?? "–").fontWeight(.semibold).monospacedDigit()
            Text(share.map { String(format: "%.0f%%", $0) } ?? "")
                .foregroundStyle(.secondary).monospacedDigit().frame(width: 44, alignment: .trailing)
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
