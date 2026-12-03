import Charts
import SwiftUI

struct TrendsView: View {
    @EnvironmentObject var engine: Engine
    @State private var range = 30

    struct Point: Identifiable {
        let id = UUID()
        let date: Date
        let value: Double
        let source: String
    }

    private static let dayFormat: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f
    }()

    /// `whoop` nil = band nights only (e.g. sleep stages, which the WHOOP import doesn't carry).
    private func points(_ band: KeyPath<Night, Double?>, _ whoop: KeyPath<WhoopDay, Double?>?) -> [Point] {
        let start = Calendar.current.date(byAdding: .day, value: -range, to: Date())!
        let b = engine.nights.compactMap { n in n[keyPath: band].map { Point(date: n.date, value: $0, source: "Band") } }
        let bandDays = Set(b.map { Self.dayFormat.string(from: $0.date) })
        let w = engine.whoopDays.compactMap { d -> Point? in
            guard let whoop, !bandDays.contains(d.day), let v = d[keyPath: whoop], let date = Self.dayFormat.date(from: d.day)
            else { return nil }
            return Point(date: date, value: v, source: "WHOOP history")
        }
        return (w + b).filter { $0.date >= start }.sorted { $0.date < $1.date }
    }

    /// Recovery per morning (yyyy-MM-dd): band nights first, WHOOP history where there is no band night.
    private var recoveryByDay: [String: Double] {
        var out: [String: Double] = [:]
        for d in engine.whoopDays { if let r = d.recovery { out[d.day] = r } }
        for n in engine.nights { if let r = n.recovery { out[Self.dayFormat.string(from: n.date)] = r } }
        return out
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    // Weekly report: last 7 days vs the 7 before (Reports/WeeklyReport*.swift)
                    NavigationLink { WeeklyReportScreen() } label: {
                        WeeklyReportCard(report: WeeklyReport(nights: engine.nights, checkIns: []))
                    }
                    .buttonStyle(.plain)
                    Picker("Range", selection: $range) {
                        Text("30 days").tag(30); Text("90 days").tag(90); Text("1 year").tag(365); Text("All").tag(3650)
                    }
                    .pickerStyle(.segmented)
                    SectionHeader("Recovery calendar", info: .recovery)
                    RecoveryCalendar(recoveryByDay: recoveryByDay)
                    SectionHeader("Fitness", info: .fitnessAge)
                    NavigationLink { FitnessAgeView() } label: {
                        FitnessAgeRow().cardStyle()
                    }
                    .buttonStyle(.plain)
                    SectionHeader("Recovery", info: .recovery, trailing: "drag a chart to read a day")
                    chart("Recovery", "%", points(\.recovery, \.recovery), color: Theme.recovery)
                    SectionHeader("Heart & lungs", info: .hrv)
                    chart("HRV", "ms", points(\.hrv, \.hrv))
                    chart("Resting heart rate", "bpm", points(\.rhr, \.rhr))
                    chart("Breathing rate (asleep)", "/min", points(\.respRate, \.respRate))
                    chart("Skin temperature (asleep)", "°C", points(\.skinTempC, \.skinTemp))
                    chart("Blood oxygen (asleep)", "%", points(\.spo2, \.spo2))
                    SectionHeader("Sleep & strain", info: .sleepPerformance)
                    chart("Sleep performance", "%", points(\.sleepPerformanceOpt, \.sleepPerformance), color: Theme.sleepPerformance)
                    chart("Day strain", "", points(\.dayStrain, \.strain))
                    chart("Restorative sleep · estimate", "%", points(\.restorativePct, nil))
                    Text("Restorative sleep = deep + REM share of your sleep, estimated from the band's heart rate, HRV and movement (tuned to your long-term WHOOP averages).")
                        .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
            }
            .screenBackground()
            .navigationTitle("Trends")
        }
        // Keeps the repeating Sunday "weekly report" reminder scheduled (or removed) to match its setting.
        .task { WeeklyReportNotifier.refresh() }
    }

    private func chart(_ title: String, _ unit: String, _ pts: [Point], color: ((Double?) -> Color)? = nil) -> some View {
        TrendChartCard(title: title, unit: unit, pts: pts, color: color, smallDots: range > 90)
    }
}

/// One trend card: title + latest value, and a line chart you can scrub with a thumb to read any day's value.
private struct TrendChartCard: View {
    let title: String
    let unit: String
    let pts: [TrendsView.Point]
    let color: ((Double?) -> Color)?
    let smallDots: Bool
    @State private var scrubX: Date?

    private func format(_ v: Double) -> String {
        switch unit {
        case "": return String(format: "%.1f", v)          // strain keeps its decimal
        case "%": return String(format: "%.0f%%", v)
        case "°C", "/min": return String(format: "%.1f %@", v, unit)   // small changes matter here
        default: return String(format: "%.0f %@", v, unit)
        }
    }

    /// "Tue Dec 2 · 62%" (imported WHOOP history days are marked as such).
    private func label(_ p: TrendsView.Point) -> String {
        let text = ChartScrub.day(p.date) + " · " + format(p.value)
        return p.source == "Band" ? text : text + " · WHOOP"
    }

    private func dotColor(_ p: TrendsView.Point) -> Color {
        if let color { return color(p.value) }
        return p.source == "Band" ? Theme.accent : Color.gray
    }

    /// Average over the shown range, for the small "avg" line next to the latest value.
    private var average: Double? {
        pts.isEmpty ? nil : pts.reduce(0) { $0 + $1.value } / Double(pts.count)
    }

    private var lineColor: Color {
        if let color, let last = pts.last { return color(last.value) }
        return Theme.accent
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if pts.isEmpty {
                Text("No data in this range").font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 150)
            } else {
                chartView
            }
        }
        .cardStyle()
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title.uppercased()).font(.caption.weight(.heavy)).tracking(1).foregroundStyle(Theme.secondaryText)
                Text(average.map { "range avg " + format($0) } ?? " ")
                    .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer()
            Text(pts.last.map { format($0.value) } ?? "–")
                .font(Theme.number(24, .heavy)).monospacedDigit()
                .foregroundStyle(color == nil ? Color.primary : lineColor)
                .contentTransition(.numericText())
        }
    }

    private var chartView: some View {
        let picked = ChartScrub.nearest(pts, to: scrubX) { $0.date }
        return Chart {
            ForEach(pts) { p in
                LineMark(x: .value("Date", p.date), y: .value(title, p.value))
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .foregroundStyle(by: .value("Source", p.source))
                if let color {
                    PointMark(x: .value("Date", p.date), y: .value(title, p.value))
                        .symbolSize(smallDots ? 12 : 30)
                        .foregroundStyle(color(p.value))
                }
            }
            if let p = picked {
                ScrubMarker(x: p.date, y: p.value, text: label(p), color: dotColor(p))
            }
        }
        .chartForegroundStyleScale(["WHOOP history": Color.gray, "Band": Theme.accent])
        .chartYScale(domain: .automatic(includesZero: false))
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine().foregroundStyle(Theme.track)
                AxisValueLabel(format: .dateTime.month(.abbreviated).day())
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine().foregroundStyle(Theme.track)
                AxisValueLabel()
            }
        }
        .chartLegend(position: .bottom, alignment: .leading)
        .chartScrub($scrubX)
        .frame(height: 160)
    }
}


/// Month calendar with each day's number coloured by that morning's recovery (red / yellow / green).
struct RecoveryCalendar: View {
    let recoveryByDay: [String: Double]
    @State private var month = Calendar.current.date(from: Calendar.current.dateComponents([.year, .month], from: Date()))!

    private let cal = Calendar.current
    private static let key: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f }()
    private static let title: DateFormatter = { let f = DateFormatter(); f.dateFormat = "LLLL yyyy"; return f }()

    private var days: [Date?] {
        guard let range = cal.range(of: .day, in: .month, for: month) else { return [] }
        let lead = (cal.component(.weekday, from: month) - cal.firstWeekday + 7) % 7
        return Array(repeating: nil, count: lead) + range.map { cal.date(byAdding: .day, value: $0 - 1, to: month) }
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Button { shift(-1) } label: { Image(systemName: "chevron.left").font(.footnote.weight(.bold)) }
                Spacer()
                Text(Self.title.string(from: month).uppercased())
                    .font(.subheadline.weight(.heavy)).tracking(1.2)
                Spacer()
                Button { shift(1) } label: { Image(systemName: "chevron.right").font(.footnote.weight(.bold)) }
            }
            let symbols = cal.veryShortWeekdaySymbols
            let ordered = Array(symbols[(cal.firstWeekday - 1)...] + symbols[..<(cal.firstWeekday - 1)])
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 7), spacing: 12) {
                ForEach(Array(ordered.enumerated()), id: \.offset) { _, s in
                    Text(s).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                ForEach(Array(days.enumerated()), id: \.offset) { _, day in
                    if let day {
                        dayCell(day)
                    } else {
                        Color.clear.frame(height: 30)
                    }
                }
            }
            HStack(spacing: 14) {
                legend(Theme.red, "< 34%"); legend(Theme.yellow, "34–66%"); legend(Theme.green, "≥ 67%")
            }
            .font(.caption)
        }
        .cardStyle()
    }

    /// Day number on a faint recovery-coloured disc, with the score underneath.
    private func dayCell(_ day: Date) -> some View {
        let r = recoveryByDay[Self.key.string(from: day)]
        let c: Color = r == nil ? Color.secondary : Theme.recovery(r)
        return VStack(spacing: 2) {
            Text("\(cal.component(.day, from: day))")
                .font(Theme.number(15, .heavy)).monospacedDigit()
                .foregroundStyle(c)
                .frame(width: 30, height: 30)
                .background(c.opacity(r == nil ? 0 : 0.16), in: Circle())
            Text(r.map { String(format: "%.0f", $0) } ?? " ")
                .font(.system(size: 9, weight: .semibold, design: .rounded)).foregroundStyle(.secondary).monospacedDigit()
        }
    }

    private func legend(_ c: Color, _ t: String) -> some View {
        HStack(spacing: 4) { Circle().fill(c).frame(width: 8, height: 8); Text(t).foregroundStyle(.secondary) }
    }

    private func shift(_ n: Int) {
        if let m = cal.date(byAdding: .month, value: n, to: month) { month = m }
    }
}
