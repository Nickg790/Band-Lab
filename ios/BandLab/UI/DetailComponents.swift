import Charts
import SwiftUI

/// Building blocks for the deep detail screens (Recovery, Sleep, Strain, VO₂ max, fitness age): a big glowing ring
/// header, "vs your usual" contributor rows, a 7/30-day mini trend with thumb scrubbing, small stat tiles and
/// section headers with an ⓘ button. Everything is prefixed `Detail` so it can't clash with the shared components.

// MARK: - Ring header

/// Big glowing ring with a bold rounded number in the middle (the hero of each detail screen).
struct DetailRing: View {
    let value: Double?
    let max: Double
    let color: Color
    var unit: String = ""
    var decimals = 0
    var size: CGFloat = 196
    var line: CGFloat = 16

    private var fraction: Double { Swift.min(1, Swift.max(0, (value ?? 0) / max)) }
    private var valueText: String { value.map { String(format: "%.\(decimals)f", $0) } ?? "–" }

    var body: some View {
        ZStack {
            Circle().stroke(color.opacity(0.14), lineWidth: line)
            arc
            VStack(spacing: 0) {
                Text(valueText)
                    .font(.system(size: size * 0.29, weight: .heavy, design: .rounded))
                    .monospacedDigit()
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                if !unit.isEmpty && value != nil {
                    Text(unit).font(.system(size: size * 0.09, weight: .bold, design: .rounded)).foregroundStyle(.secondary)
                }
            }
            .padding(line * 1.6)
        }
        .frame(width: size, height: size)
    }

    private var arc: some View {
        Circle()
            .trim(from: 0, to: CGFloat(fraction))
            .stroke(AngularGradient(colors: [color.opacity(0.55), color], center: .center,
                                    startAngle: .degrees(0), endAngle: .degrees(360 * fraction)),
                    style: StrokeStyle(lineWidth: line, lineCap: .round))
            .rotationEffect(.degrees(-90))
            .shadow(color: color.opacity(0.7), radius: 10)
            .shadow(color: color.opacity(0.35), radius: 22)
            .animation(.easeOut(duration: 0.8), value: value)
    }
}

/// Ring + title + a one-line verdict + an optional caption, centred, on the black background.
struct DetailHero: View {
    let title: String
    let value: Double?
    let max: Double
    let color: Color
    var unit: String = ""
    var decimals = 0
    var verdict: String? = nil
    var caption: String? = nil

    var body: some View {
        VStack(spacing: 10) {
            DetailRing(value: value, max: max, color: color, unit: unit, decimals: decimals)
            Text(title.uppercased()).font(.caption.weight(.heavy)).tracking(1.4).foregroundStyle(.secondary)
            if let verdict, !verdict.isEmpty {
                Text(verdict).font(.title3.weight(.bold)).foregroundStyle(color).multilineTextAlignment(.center)
            }
            if let caption {
                Text(caption).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }
}

// MARK: - Section header

/// Section title with an ⓘ that opens the plain-language explanation of the metric.
struct DetailHeader: View {
    let title: String
    var info: MetricInfo? = nil
    init(_ title: String, info: MetricInfo? = nil) { self.title = title; self.info = info }

    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(.caption.weight(.heavy)).tracking(1)
            Spacer()
            if let info { MetricInfoButton(info).textCase(nil) }
        }
    }
}

// MARK: - Stat tiles

struct DetailStat: Identifiable {
    var id: String { label }
    let label: String
    let value: String
    var color: Color = .primary
}

/// Two to four small bold numbers side by side.
struct DetailStatRow: View {
    let stats: [DetailStat]

    var body: some View {
        HStack(spacing: 8) {
            ForEach(stats) { s in tile(s) }
        }
    }

    private func tile(_ s: DetailStat) -> some View {
        VStack(spacing: 4) {
            Text(s.value).font(.system(.title3, design: .rounded).weight(.bold)).monospacedDigit()
                .foregroundStyle(s.color).lineLimit(1).minimumScaleFactor(0.6)
            Text(s.label.uppercased()).font(.caption2.weight(.bold)).tracking(0.6).foregroundStyle(.secondary)
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: - Contributor row (value vs your usual)

/// A value vs your usual, with the difference and a small centred bar (right = above usual, left = below).
/// `higherIsBetter` nil = neutral (no green / red verdict), e.g. a day that is still running.
struct DetailContributor: View {
    let icon: String
    let name: String
    let value: Double?
    let usual: Double?
    var usualLabel: String = "usual"
    var unit: String = ""
    var decimals = 0
    var higherIsBetter: Bool? = true
    /// Formats a value (defaults to "%.Nf unit"); used for durations.
    var format: ((Double) -> String)? = nil
    /// Color override (e.g. skin temperature, where any big move either way is a flag).
    var colorOverride: Color? = nil

    private func f(_ v: Double) -> String {
        if let format { return format(v) }
        let n = String(format: "%.\(decimals)f", v)
        return unit.isEmpty ? n : n + " " + unit
    }

    private var diff: Double? {
        guard let v = value, let u = usual else { return nil }
        return v - u
    }

    private var color: Color {
        if let colorOverride { return colorOverride }
        guard higherIsBetter != nil else { return .primary }
        return Theme.versusUsual(value, usual: usual, higherIsBetter: higherIsBetter)
    }

    private var diffText: String {
        guard let d = diff else { return "" }
        if let format { return (d >= 0 ? "+" : "−") + format(abs(d)) }
        let n = String(format: "%+.\(decimals)f", d)
        return unit.isEmpty ? n : n + " " + unit
    }

    /// −1…1: the difference as a share of 20 % of your usual (so ±20 % fills the half bar).
    private var deviation: Double {
        guard let d = diff, let u = usual, u != 0 else { return 0 }
        return Swift.max(-1, Swift.min(1, d / (abs(u) * 0.2)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: icon).foregroundStyle(.secondary).frame(width: 22)
                Text(name).font(.subheadline.weight(.semibold))
                Spacer()
                Text(value.map { f($0) } ?? "–")
                    .font(.system(.title3, design: .rounded).weight(.bold)).monospacedDigit()
                    .foregroundStyle(value == nil ? Color.secondary : color)
            }
            if usual != nil { DetailDeviationBar(deviation: deviation, color: color == .primary ? Theme.accent : color) }
            HStack {
                Text(usual.map { usualLabel + " " + f($0) } ?? "No usual value yet")
                Spacer()
                Text(diffText).fontWeight(.semibold).foregroundStyle(color == .primary ? Color.secondary : color)
            }
            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
        .padding(.vertical, 4)
    }
}

/// Thin track with a centre tick; the coloured part grows right (above usual) or left (below).
struct DetailDeviationBar: View {
    let deviation: Double
    let color: Color

    var body: some View {
        GeometryReader { g in
            let half = g.size.width / 2
            let w = Swift.max(3, half * CGFloat(abs(deviation)))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.08))
                Capsule().fill(color)
                    .frame(width: w)
                    .offset(x: deviation >= 0 ? half : half - w)
                    .shadow(color: color.opacity(0.6), radius: 3)
                Rectangle().fill(Color.white.opacity(0.5)).frame(width: 1.5, height: 10).offset(x: half - 0.75)
            }
        }
        .frame(height: 6)
    }
}

/// A plain progress bar (e.g. hours slept of hours needed).
struct DetailProgressBar: View {
    let fraction: Double
    let color: Color
    var height: CGFloat = 12

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.08))
                Capsule().fill(LinearGradient(colors: [color.opacity(0.6), color], startPoint: .leading, endPoint: .trailing))
                    .frame(width: Swift.max(height, g.size.width * CGFloat(Swift.min(1, Swift.max(0, fraction)))))
                    .shadow(color: color.opacity(0.6), radius: 4)
            }
        }
        .frame(height: height)
    }
}

/// "Label ........ value" with an optional caption under the value.
struct DetailLine: View {
    let name: String
    let value: String
    var note: String? = nil
    var color: Color = .primary

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(name).foregroundStyle(.secondary)
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                Text(value).fontWeight(.semibold).foregroundStyle(color).monospacedDigit()
                if let note { Text(note).font(.caption).foregroundStyle(.secondary).monospacedDigit() }
            }
        }
    }
}

// MARK: - Mini trend (7 / 30 days)

struct DetailTrendPoint: Identifiable {
    var id: Date { date }
    let date: Date
    let value: Double
}

enum DetailTrend {
    private static let dayFormat: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX"); return f
    }()

    /// One value per morning for the `days` mornings ending at `reference` (included): band nights first, imported
    /// WHOOP days where there is no band night (the same rule as `Baselines`). Missing days are left out.
    static func series(days: Int, upTo reference: Date, nights: [Night], whoop: [WhoopDay],
                       band: (Night) -> Double?, fromWhoop: ((WhoopDay) -> Double?)?) -> [DetailTrendPoint] {
        let cal = Calendar.current
        let end = cal.startOfDay(for: reference)
        guard let start = cal.date(byAdding: .day, value: -(days - 1), to: end) else { return [] }
        let lo = Baselines.key(start), hi = Baselines.key(end)
        var byDay: [String: Double] = [:]
        if let fromWhoop {
            for d in whoop where d.day >= lo && d.day <= hi { if let v = fromWhoop(d) { byDay[d.day] = v } }
        }
        for n in nights where n.isNap != true {
            let k = Baselines.key(n.date)
            if k >= lo && k <= hi, let v = band(n) { byDay[k] = v }
        }
        return byDay.compactMap { k, v in dayFormat.date(from: k).map { DetailTrendPoint(date: $0, value: v) } }
            .sorted { $0.date < $1.date }
    }

    static func nightly(_ m: Baselines.Nightly, days: Int, upTo reference: Date, nights: [Night],
                        whoop: [WhoopDay]) -> [DetailTrendPoint] {
        series(days: days, upTo: reference, nights: nights, whoop: whoop, band: m.band, fromWhoop: m.whoop)
    }
}

/// Bars for the last 7 or 30 days with a dashed average line; drag a thumb across it to read each day.
struct DetailTrendChart: View {
    /// Builds the points for a window length (7 or 30).
    let points: (Int) -> [DetailTrendPoint]
    /// Bar colour for a value.
    let color: (Double) -> Color
    /// Value text for the bubble and the average ("67%", "7h 12m").
    let format: (Double) -> String
    var yMax: Double? = nil

    @State private var days = 7
    @State private var scrubX: Date?

    var body: some View {
        let pts = points(days)
        VStack(alignment: .leading, spacing: 10) {
            Picker("Range", selection: $days) {
                Text("7 days").tag(7)
                Text("30 days").tag(30)
            }
            .pickerStyle(.segmented)
            if pts.isEmpty {
                Text("No data for this period yet.").font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                chart(pts)
                summary(pts)
            }
        }
        .padding(.vertical, 4)
    }

    private func chart(_ pts: [DetailTrendPoint]) -> some View {
        let avg = Baselines.mean(pts.map(\.value))
        let picked = ChartScrub.nearest(pts, to: scrubX) { $0.date }
        return Chart {
            ForEach(pts) { p in
                BarMark(x: .value("Day", p.date, unit: .day), y: .value("Value", p.value))
                    .foregroundStyle(color(p.value).gradient)
                    .cornerRadius(3)
                    .opacity(picked == nil || picked?.date == p.date ? 1 : 0.45)
            }
            RuleMark(y: .value("Average", avg))
                .foregroundStyle(Color.white.opacity(0.5))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
            if let p = picked {
                ScrubMarker(x: p.date, y: Optional<Double>.none, text: ChartScrub.day(p.date) + " · " + format(p.value),
                            color: color(p.value))
            }
        }
        .chartYScale(domain: 0...Swift.max(yMax ?? 0, (pts.map(\.value).max() ?? 1) * 1.1))
        .chartXAxis {
            AxisMarks(values: .stride(by: .day, count: days > 7 ? 7 : 1)) { _ in
                AxisValueLabel(format: days > 7 ? .dateTime.month(.abbreviated).day() : .dateTime.weekday(.narrow))
            }
        }
        .chartScrub($scrubX)
        .frame(height: 150)
        .padding(.top, 24)      // room for the scrub bubble
    }

    private func summary(_ pts: [DetailTrendPoint]) -> some View {
        let avg = Baselines.mean(pts.map(\.value))
        return HStack {
            Text("Average " + format(avg)).fontWeight(.semibold)
            Spacer()
            Text("\(pts.count) of \(days) days").foregroundStyle(.secondary)
        }
        .font(.caption).monospacedDigit()
    }
}

// MARK: - List styling

extension View {
    /// Pure-black detail screen with dark cards.
    func detailScreenStyle() -> some View {
        self.listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Color.black)
            .listSectionSpacing(14)
    }
}
