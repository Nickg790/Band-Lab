import Charts
import SwiftUI

/// Compact row: "Fitness age 19 · you're 21".
struct FitnessAgeRow: View {
    @EnvironmentObject var engine: Engine

    var body: some View {
        let r = FitnessAge.current(nights: engine.nights, whoop: engine.whoopDays)
        let real = Profile.current.age
        HStack(spacing: 12) {
            Image(systemName: "figure.run.circle.fill").font(.title2).foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text("Fitness age").font(.headline)
                if let r {
                    Text(String(format: "%.0f · you're %.0f", r.age, real.rounded(.down)))
                        .font(.subheadline).foregroundStyle(r.age <= real ? Theme.green : Theme.yellow)
                } else {
                    Text("Needs 2 nights of band data").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct FitnessAgeView: View {
    @EnvironmentObject var engine: Engine
    @State private var picked: Date?

    var body: some View {
        let r = FitnessAge.current(nights: engine.nights, whoop: engine.whoopDays)
        let months = FitnessAge.history(nights: engine.nights, whoop: engine.whoopDays)
        let real = Profile.current.age
        List {
            Section {
                VStack(spacing: 6) {
                    let tint: Color = r.map { $0.age <= real ? Theme.green : Theme.yellow } ?? .secondary
                    Text(r.map { String(format: "%.0f", $0.age) } ?? "–")
                        .font(.system(size: 88, weight: .heavy, design: .rounded)).monospacedDigit()
                        .foregroundStyle(tint)
                        .shadow(color: tint.opacity(0.6), radius: 14)
                    Text(String(format: "fitness age · you're %.0f", real.rounded(.down))).foregroundStyle(.secondary)
                    if let r {
                        let diff = real - r.age
                        Text(abs(diff) < 1 ? "About average for your age"
                             : String(format: "%.0f years %@ than your age", abs(diff), diff > 0 ? "younger" : "older"))
                            .font(.headline).foregroundStyle(Theme.accent)
                    }
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }
            if let r {
                Section {
                    DetailLine(name: "Age from VO₂ max", value: String(format: "%.0f", r.vo2Part))
                    DetailLine(name: "Resting heart rate", value: String(format: "%+.1f years", r.rhrYears),
                               color: r.rhrYears <= 0 ? Theme.green : Theme.yellow)
                    DetailLine(name: "HRV", value: String(format: "%+.1f years", r.hrvYears),
                               color: r.hrvYears <= 0 ? Theme.green : Theme.yellow)
                } header: { DetailHeader("What makes it up", info: .fitnessAge) }
            }
            if months.count >= 2 {
                Section("By month (WHOOP history + band)") {
                    Chart {
                        ForEach(months) { m in
                            LineMark(x: .value("Month", m.date), y: .value("Fitness age", m.age))
                                .foregroundStyle(Theme.accent)
                            PointMark(x: .value("Month", m.date), y: .value("Fitness age", m.age))
                                .foregroundStyle(Theme.accent).symbolSize(20)
                        }
                        RuleMark(y: .value("Your age", real)).foregroundStyle(.secondary)
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        if let x = picked, let m = ChartScrub.nearest(months, to: x, by: { $0.date }) {
                            ScrubMarker(x: m.date, y: m.age,
                                        text: m.date.formatted(.dateTime.month(.abbreviated).year()) + String(format: " · %.1f", m.age),
                                        color: Theme.accent)
                        }
                    }
                    .chartScrub($picked)
                    .frame(height: 200)
                    .padding(.top, 22)
                    Text("Dashed line = your real age. Lower is fitter. Older months use that month's resting heart rate and HRV.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Section {
                Text(FitnessAge.explanation).font(.subheadline)
            } header: { DetailHeader("How it's worked out") }
            MetricInfoSection(.fitnessAge)
        }
        .detailScreenStyle()
        .navigationTitle("Fitness age")
    }
}
