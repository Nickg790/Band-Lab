import SwiftUI

// MARK: - Card at the top of Trends

/// The prominent "This week" card on Trends; opens the full weekly report.
struct WeeklyReportCard: View {
    let report: WeeklyReport

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Label("THIS WEEK", systemImage: "calendar").font(.caption.weight(.bold)).tracking(1)
                    .foregroundStyle(Theme.accent)
                if report.hasEnoughNights {
                    Text(report.headline).font(.subheadline).foregroundStyle(.primary)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Needs a few more nights (\(report.thisWeek.count) of \(WeeklyReport.minNights) so far).")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            if report.hasEnoughNights, let rec = report.metric("Recovery"), let avg = rec.thisWeek {
                VStack(spacing: 2) {
                    Text("\(Int(avg.rounded()))%").font(.system(size: 30, weight: .bold, design: .rounded))
                        .monospacedDigit().foregroundStyle(Theme.recovery(avg))
                    WeeklyChangeLabel(metric: rec)
                }
            }
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
        }
        .padding()
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.accent.opacity(0.5), lineWidth: 1))
        .contentShape(Rectangle())
    }
}

/// Arrow plus signed change vs last week. Green = better, yellow = a bit worse, red = clearly worse (> 10 %),
/// grey for metrics where neither direction is "good" (strain, calories).
struct WeeklyChangeLabel: View {
    let metric: WeeklyReport.Metric

    var body: some View {
        if let c = metric.change, metric.isNoticeable {
            HStack(spacing: 3) {
                Image(systemName: c > 0 ? "arrowtriangle.up.fill" : "arrowtriangle.down.fill").font(.system(size: 9))
                Text(WeeklyReport.format(c, decimals: metric.decimals, signed: true) + unitText)
                    .font(.caption.weight(.semibold)).monospacedDigit()
            }
            .foregroundStyle(color)
        } else if metric.change != nil {
            Text("same").font(.caption).foregroundStyle(.secondary)
        } else {
            Text("–").font(.caption).foregroundStyle(.secondary)
        }
    }

    /// Percent metrics change in percentage points.
    private var unitText: String {
        metric.unit == "%" ? " pts" : metric.unit.isEmpty || metric.unit == "kcal" ? "" : " " + metric.unit
    }

    private var color: Color {
        guard let better = metric.isBetter else { return .secondary }
        if better { return Theme.green }
        return abs(metric.relativeChange ?? 0) > 10 ? Theme.red : Theme.yellow
    }
}

// MARK: - Report screen

struct WeeklyReportScreen: View {
    @EnvironmentObject var engine: Engine
    @AppStorage(WeeklyReportNotifier.enabledKey) private var weeklyOn = true
    @AppStorage(WeeklyReportNotifier.morningSummaryKey) private var morningOn = true
    @State private var checkIns: [CheckIn] = []
    @State private var denied = false

    private var report: WeeklyReport { WeeklyReport(nights: engine.nights, checkIns: checkIns) }

    var body: some View {
        let r = report
        List {
            if r.hasEnoughNights {
                Section { Text(r.summary).font(.body).padding(.vertical, 4) }
                averages(r)
                highlights(r)
                if let text = r.bedtimeText {
                    Section("Bedtime consistency") {
                        Text(text)
                        Text("Based on when you fell asleep each night (standard deviation of sleep onset).")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                workouts(r)
                checkInSection(r)
            } else {
                Section {
                    ContentUnavailableView {
                        Label("Needs a few more nights", systemImage: "moon.zzz")
                    } description: {
                        Text("The weekly report needs at least \(WeeklyReport.minNights) nights from the last 7 days; "
                             + "you have \(r.thisWeek.count) so far. Wear the band to sleep and check back in a day or two.")
                    }
                }
            }
            settings
        }
        .navigationTitle("This week")
        .onAppear {
            checkIns = Store.shared.checkIns()
            WeeklyReportNotifier.refresh()
            WeeklyReportNotifier.notificationsDenied { denied = $0 }
        }
        .onChange(of: weeklyOn) { _, _ in WeeklyReportNotifier.refresh() }
    }

    // MARK: sections

    private func averages(_ r: WeeklyReport) -> some View {
        Section {
            ForEach(r.metrics) { m in
                HStack(spacing: 10) {
                    Image(systemName: m.icon).foregroundStyle(.secondary).frame(width: 24)
                    Text(m.id).lineLimit(2)
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(value(m.thisWeek, m)).fontWeight(.semibold).monospacedDigit()
                            .foregroundStyle(m.id == "Recovery" ? Theme.recovery(m.thisWeek) : .primary)
                        Text(m.lastWeek.map { "last week " + value($0, m) } ?? "no data last week")
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                    WeeklyChangeLabel(metric: m).frame(minWidth: 62, alignment: .trailing)
                }
            }
        } header: {
            Text("Averages · last 7 days vs the 7 before")
        } footer: {
            if r.excludesOngoingDay {
                Text("Today's strain, steps and calories are left out until the day is over.")
            }
        }
    }

    private func value(_ v: Double?, _ m: WeeklyReport.Metric) -> String {
        guard let v else { return "–" }
        return WeeklyReport.format(v, decimals: m.decimals) + (m.unit.isEmpty ? "" : " " + m.unit)
    }

    @ViewBuilder private func highlights(_ r: WeeklyReport) -> some View {
        if let best = r.best {
            Section("Best and worst night") {
                highlight("Best", best, best: true)
                if let worst = r.worst { highlight("Worst", worst, best: false) }
                Text("Compared with this week's averages.").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func highlight(_ title: String, _ h: WeeklyReport.Highlight, best: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.subheadline.weight(.semibold))
                Text(h.night.date.formatted(.dateTime.weekday(.wide).month().day())).foregroundStyle(.secondary)
                Spacer()
                Text(h.night.recovery.map { "\(Int($0.rounded())) %" } ?? "–").fontWeight(.bold).monospacedDigit()
                    .foregroundStyle(Theme.recovery(h.night.recovery))
            }
            Text(driverText(h, best: best)).font(.footnote).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                ForEach(h.contributors) { c in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(c.id).font(.caption2).foregroundStyle(.secondary)
                        Text(WeeklyReport.format(c.diff, decimals: c.decimals, signed: true) + " " + c.unit)
                            .font(.caption.weight(.semibold)).monospacedDigit()
                            .foregroundStyle(abs(c.goodness) < 0.5 ? Color.secondary : c.goodness > 0 ? Theme.green : Theme.yellow)
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func driverText(_ h: WeeklyReport.Highlight, best: Bool) -> String {
        guard !h.drivers.isEmpty else { return "Nothing stood out; a mix of small differences." }
        let words = h.drivers.map { c -> String in
            switch c.id {
            case "HRV": return c.diff > 0 ? "higher HRV" : "lower HRV"
            case "Resting heart rate": return c.diff < 0 ? "a lower resting heart rate" : "a higher resting heart rate"
            default: return c.diff > 0 ? "more sleep" : "less sleep"
            }
        }
        return "Mostly " + words.joined(separator: " and ") + " than your average this week."
    }

    @ViewBuilder private func workouts(_ r: WeeklyReport) -> some View {
        if let w = r.workouts {
            Section("Workouts · detected automatically") {
                if w.count == 0 {
                    Text("No workouts detected this week.").foregroundStyle(.secondary)
                } else {
                    Row(name: "Workouts", value: "\(w.count)")
                    Row(name: "Total time", value: WeeklyReport.duration(w.minutes))
                    Row(name: "Total workout strain", value: WeeklyReport.format(w.strain, decimals: 1))
                }
                if let l = r.lastWorkouts {
                    Text("Last week: \(l.count) workout\(l.count == 1 ? "" : "s"), \(WeeklyReport.duration(l.minutes)).")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private func checkInSection(_ r: WeeklyReport) -> some View {
        Section("What moved your recovery this week") {
            if r.habits.isEmpty {
                Text(r.checkInMornings == 0
                     ? "No check-ins this week yet. Answer the morning check-in to see what goes with better or worse recovery."
                     : "Not enough to compare yet: each question needs at least 2 yes and 2 no answers this week (\(r.checkInMornings) check-ins so far).")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                ForEach(r.habits) { h in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(h.text)
                            Spacer()
                            Text(WeeklyReport.format(h.diff, decimals: 0, signed: true) + " pts with yes")
                                .font(.caption.weight(.semibold)).monospacedDigit()
                                .foregroundStyle(abs(h.diff) < 3 ? Color.secondary : h.diff > 0 ? Theme.green : Theme.red)
                        }
                        Text("Recovery after yes \(Int(h.yesAvg.rounded())) % (\(h.yesCount)) · after no \(Int(h.noAvg.rounded())) % (\(h.noCount))")
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .padding(.vertical, 2)
                }
                Text("From a small sample (\(r.checkInMornings) mornings), and other things changed too: a hint, not proof.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private var settings: some View {
        Section {
            Toggle(isOn: $weeklyOn) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Weekly report reminder")
                    Text("Sundays at 18:00").font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: $morningOn) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Morning summary")
                    Text("After your morning sync").font(.caption).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Notifications")
        } footer: {
            if denied {
                Text("Notifications are turned off for Band Lab in iOS Settings, so these won't arrive.")
            }
        }
    }
}
