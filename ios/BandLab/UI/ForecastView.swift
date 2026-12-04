import SwiftUI
import Charts

/// Today › Forecast and More › Forecast: getting-sick risk, a "what if" for tomorrow's recovery and a week ahead.
struct ForecastView: View {
    @ObservedObject private var engine = Engine.shared
    @State private var sleepHours = 7.5
    @State private var alcohol = false
    @State private var bedLate = 0.0
    @State private var strain = DayTracker.shared.today?.strain ?? 10
    @State private var weekHours = 7.5

    private var usual: Forecast.Usual? { Forecast.usual(nights: engine.nights, whoop: engine.whoopDays) }
    private var lastDebt: Double {
        guard let n = engine.nights.last(where: { $0.isNap != true }) else { return 0 }
        return min(128, max(0, 0.5 * (n.sleepNeedMin - n.asleepMin)))
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                SectionHeader("Getting sick")
                IllnessCard(ill: Forecast.illness(Forecast.series(nights: engine.nights, whoop: engine.whoopDays)))
                if let u = usual {
                    let a = Forecast.alcoholEffect(nights: engine.nights)
                    SectionHeader("What if · tomorrow's recovery")
                    whatIf(u, a)
                    SectionHeader("Week ahead")
                    week(u, a)
                } else {
                    Text("The recovery forecasts need a few nights or an imported WHOOP export.")
                        .font(.footnote).foregroundStyle(.secondary).cardStyle()
                }
            }
            .padding(.horizontal)
            .padding(.bottom, 24)
        }
        .screenBackground()
        .navigationTitle("Forecast")
    }

    private func whatIf(_ u: Forecast.Usual, _ a: (logHRV: Double, rhr: Double, personal: Bool)) -> some View {
        let o = Forecast.recovery(.init(sleepHours: sleepHours, alcohol: alcohol, bedLateHours: bedLate, strain: strain),
                                  usual: u, debtMin: lastDebt, alcohol: a)
        let base = Forecast.recovery(.init(sleepHours: sleepHours, alcohol: false, bedLateHours: 0, strain: strain),
                                     usual: u, debtMin: lastDebt, alcohol: a)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(String(format: "%.0f%%", o.recovery))
                    .font(Theme.number(48, .heavy)).foregroundStyle(Theme.recovery(o.recovery))
                    .contentTransition(.numericText()).animation(.snappy, value: o.recovery)
                Text(String(format: "likely %.0f-%.0f", max(1, o.recovery - Forecast.recoveryMAE), min(99, o.recovery + Forecast.recoveryMAE)))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(String(format: "Sleep %.0f%%", o.sleepPerf)).font(.caption.weight(.bold))
                    Text(String(format: "need %.1f h", o.need / 60)).font(.caption2).foregroundStyle(.secondary)
                }
            }
            slider("Sleep", $sleepHours, 4...10, 0.5, String(format: "%.1f h", sleepHours))
            slider("Bedtime later than usual", $bedLate, 0...4, 0.5, bedLate == 0 ? "on time" : String(format: "+%.1f h", bedLate))
            slider("Today's strain", $strain, 0...21, 0.5, String(format: "%.1f", strain))
            Toggle("Alcohol tonight", isOn: $alcohol).tint(Theme.red)
            if alcohol || bedLate > 0 {
                Text(String(format: "Costs about %.0f points of recovery.", base.recovery - o.recovery))
                    .font(.footnote.weight(.semibold)).foregroundStyle(Theme.yellow)
            }
            Text("Uses the recovery formula fitted to your WHOOP scores, your 60-day usual and this week's HRV trend. Alcohol: \(a.personal ? "your own check-ins" : "a typical effect until you have 4+ check-ins with alcohol"). The real number usually lands within ±7.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .cardStyle()
    }

    private func week(_ u: Forecast.Usual, _ a: (logHRV: Double, rhr: Double, personal: Bool)) -> some View {
        let days = Forecast.week(.init(sleepHours: weekHours, alcohol: false, bedLateHours: 0, strain: strain),
                                 usual: u, startDebt: lastDebt, alcohol: a)
        return VStack(alignment: .leading, spacing: 10) {
            slider("Sleep every night", $weekHours, 4...10, 0.5, String(format: "%.1f h", weekHours))
            Chart {
                ForEach(days, id: \.day) { d in
                    BarMark(x: .value("day", Calendar.current.date(byAdding: .day, value: d.day, to: Date())!, unit: .day),
                            y: .value("recovery", d.recovery))
                        .foregroundStyle(Theme.recovery(d.recovery))
                        .annotation(position: .top) { Text(String(format: "%.0f", d.recovery)).font(.caption2) }
                }
            }
            .chartYScale(domain: 0...100)
            .chartXAxis { AxisMarks(values: .stride(by: .day)) { _ in AxisValueLabel(format: .dateTime.weekday(.narrow)) } }
            .frame(height: 150)
            if let lastD = days.last {
                Text(String(format: "Sleep debt by then: %.0f min. Same strain every day; HRV drifts back to your usual.", lastD.debt))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .cardStyle()
    }

    private func slider(_ name: String, _ v: Binding<Double>, _ r: ClosedRange<Double>, _ step: Double, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack { Text(name).font(.subheadline); Spacer(); Text(label).font(.subheadline.weight(.bold)).monospacedDigit() }
            Slider(value: v, in: r, step: step).tint(Theme.accent)
        }
    }
}

struct IllnessCard: View {
    let ill: Forecast.Illness?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let i = ill {
                let color = i.sickNowDays > 0 ? Theme.red : [Theme.green, Theme.accent, Theme.yellow][i.band]
                HStack(alignment: .firstTextBaseline) {
                    Text(i.sickNowDays > 0 ? "Run down now" : Forecast.bands[i.band].name + " risk")
                        .font(.title2.weight(.heavy)).foregroundStyle(color)
                    Spacer()
                    if i.sickNowDays == 0 {
                        Text(String(format: "%.1f%% in 3 days", i.chance * 100)).font(.subheadline.weight(.bold)).monospacedDigit()
                    }
                }
                if i.sickNowDays > 0 {
                    let left = max(0, Forecast.episodeMedianDays - i.sickNowDays)
                    Text("Resting HR is up and HRV is down, like your past sick spells (day \(i.sickNowDays)). Those usually lasted \(Forecast.episodeMedianDays) days (\(Forecast.episodeRange.lowerBound)-\(Forecast.episodeRange.upperBound)), so \(left > 0 ? "expect about \(left) more day\(left == 1 ? "" : "s")" : "it should ease soon").")
                        .font(.subheadline)
                }
                signals(i.today)
                Text(String(format: "Model trained on your own history: it ranks risky days right about %.0f%% of the time (50%% = guessing). A heads-up, not a diagnosis. If you do get sick, your past episodes lasted %d days on average.", Forecast.modelAUC * 100, Forecast.episodeMedianDays))
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Needs about 2 weeks of nights (or an imported WHOOP export).").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .cardStyle()
    }

    private func signals(_ d: Forecast.Deviation) -> some View {
        HStack(spacing: 14) {
            sig("Resting HR", d.rhr.map { String(format: "%+.0f", $0) }, (d.rhr ?? 0) >= 3)
            sig("HRV", d.hrv.map { String(format: "%+.0f%%", (exp($0) - 1) * 100) }, (d.hrv ?? 0) <= log(0.85))
            sig("Skin temp", d.skin.map { String(format: "%+.1f°", $0) }, (d.skin ?? 0) >= 0.5)
            sig("Breathing", d.resp.map { String(format: "%+.1f", $0) }, (d.resp ?? 0) >= 1)
        }
    }

    private func sig(_ name: String, _ v: String?, _ off: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(name).font(.caption2).foregroundStyle(.secondary)
            Text(v ?? "–").font(.subheadline.weight(.bold)).monospacedDigit().foregroundStyle(off ? Theme.yellow : .primary)
        }
    }
}

/// Small Today card that opens the Forecast screen.
struct ForecastChip: View {
    @ObservedObject private var engine = Engine.shared

    var body: some View {
        NavigationLink { ForecastView() } label: {
            HStack(spacing: 10) {
                Image(systemName: "chart.line.uptrend.xyaxis").foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Forecast").font(.subheadline.weight(.bold))
                    Text(line).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.secondary)
            }
            .cardStyle()
        }
        .buttonStyle(.plain)
    }

    private var line: String {
        guard let i = Forecast.illness(Forecast.series(nights: engine.nights, whoop: engine.whoopDays)) else {
            return "Sick risk, what-if recovery, week ahead"
        }
        if i.sickNowDays > 0 { return "Looks run down (day \(i.sickNowDays)) · what-if recovery" }
        return "\(Forecast.bands[i.band].name) sick risk · what-if recovery · week ahead"
    }
}
