import Charts
import SwiftUI

// Building blocks for the Live screen (LiveView.swift). Kept small and separate so the compiler can type-check
// each body quickly.

/// How current a metric is: `note` nil = current; otherwise a short "Last reading 10:42 · updating" style line.
/// `old` = the newest point is more than an hour old, so "1-hour" labels would be misleading.
struct LiveFreshness {
    var note: String?
    var old: Bool
    static let current = LiveFreshness(note: nil, old: false)
}

// MARK: chrome

/// Horizontal tab chips; the selected one is filled and softly glowing.
struct LiveTabBar: View {
    @Binding var tab: LiveView.Tab

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(LiveView.Tab.allCases) { t in chip(t) }
            }
            .padding(.vertical, 4)
        }
    }

    private func chip(_ t: LiveView.Tab) -> some View {
        let on = tab == t
        return Label(t.rawValue, systemImage: t.icon)
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(on ? AnyShapeStyle(LinearGradient(colors: [Theme.accent, Theme.sleep],
                                                          startPoint: .topLeading, endPoint: .bottomTrailing))
                           : AnyShapeStyle(Theme.card), in: Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(on ? 0.0 : 0.06), lineWidth: 1))
            .shadow(color: on ? Theme.accent.opacity(0.5) : .clear, radius: 8)
            .foregroundStyle(on ? Color.white : Color.primary)
            .contentShape(Capsule())
            .onTapGesture { withAnimation(.snappy) { tab = t } }
    }
}

/// Near-black page background with a faint coloured glow at the top.
struct LiveBackdrop: View {
    let tint: Color

    var body: some View {
        ZStack {
            Color.black
            RadialGradient(colors: [tint.opacity(0.22), .clear], center: .top, startRadius: 0, endRadius: 420)
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.6), value: tint)
    }
}

/// A card with a soft glow of `tint` from the top.
struct LiveGlowCard: View {
    let tint: Color

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22)
        return ZStack {
            shape.fill(Theme.card)
            shape.fill(RadialGradient(colors: [tint.opacity(0.32), .clear], center: .top,
                                      startRadius: 0, endRadius: 240))
            shape.stroke(tint.opacity(0.28), lineWidth: 1)
        }
    }
}

/// Section title with a live dot (when live) and the ⓘ explanation button.
struct LivePanelHeader: View {
    let title: String
    let info: MetricInfo
    var live: Bool = false

    var body: some View {
        HStack(spacing: 8) {
            Text(title.uppercased()).font(.caption.weight(.bold)).tracking(1.2).foregroundStyle(.secondary)
            if live {
                HStack(spacing: 4) {
                    Circle().fill(Theme.red).frame(width: 6, height: 6)
                    Text("LIVE").font(.caption2.weight(.heavy)).foregroundStyle(Theme.red)
                }
            }
            Spacer()
            MetricInfoButton(info)
        }
    }
}

/// "Last reading 10:42 · updating" with a tiny spinner; never replaces the value, only explains its age.
struct LiveUpdatingLabel: View {
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.mini)
            Text(text).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Placeholder used only when there has never been any data (so the card keeps its shape and says why).
struct LiveEmptyChart: View {
    let text: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "waveform.path").font(.title2).foregroundStyle(.secondary)
            Text(text).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: heart hero

/// The big live heart-rate number in a glowing heart-rate-reserve ring, with a heart that beats at your pulse.
struct LiveHeartHero: View {
    /// Live heart rate (drives the pulse); nil = not streaming.
    let bpm: Int?
    /// The number shown (live, or the last known reading).
    let shown: Int?
    let color: Color
    /// Share of heart-rate reserve, 0...1, for the ring.
    let reserve: Double
    let caption: String

    var body: some View {
        ZStack {
            Circle().stroke(Theme.line, lineWidth: 12)
            Circle()
                .trim(from: 0, to: CGFloat(min(1, max(0.02, reserve))))
                .stroke(AngularGradient(colors: [color.opacity(0.35), color], center: .center),
                        style: StrokeStyle(lineWidth: 12, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .shadow(color: color.opacity(0.7), radius: 12)
                .animation(.easeInOut(duration: 0.6), value: reserve)
            VStack(spacing: 2) {
                LivePulsingHeart(bpm: bpm, color: color)
                Text(shown.map(String.init) ?? "--")
                    .font(.system(size: 84, weight: .heavy, design: .rounded)).monospacedDigit()
                    .foregroundStyle(bpm == nil ? Color.primary.opacity(0.75) : color)
                    .contentTransition(.numericText())
                    .animation(.snappy, value: shown)
                    .lineLimit(1).minimumScaleFactor(0.6)
                Text(caption).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 24)
        }
        .frame(width: 250, height: 250)
    }
}

/// A heart symbol that "beats" once per heartbeat (quick swell, slower fall), driven by the clock.
struct LivePulsingHeart: View {
    let bpm: Int?
    let color: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: bpm == nil)) { ctx in
            Image(systemName: "heart.fill")
                .font(.system(size: 24))
                .foregroundStyle(color)
                .scaleEffect(scale(ctx.date))
                .shadow(color: color.opacity(0.8), radius: 8)
        }
    }

    private func scale(_ d: Date) -> CGFloat {
        guard let bpm, bpm > 0 else { return 1 }
        let period = 60.0 / Double(bpm)
        let phase = d.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
        let beat = phase < 0.15 ? phase / 0.15 : max(0, 1 - (phase - 0.15) / 0.35)
        return 1 + 0.2 * CGFloat(beat)
    }
}

// MARK: chips vs usual

struct LiveChipItem: Identifiable {
    var id: String { name }
    let name: String
    let value: String
    let color: Color
    /// The verdict words ("normal for you (usual 62 ms)", "above your usual …").
    let words: String

    var arrow: String? {
        if words.hasPrefix("normal") { return "equal" }
        if words.hasPrefix("above") { return "arrow.up.right" }
        if words.hasPrefix("below") { return "arrow.down.right" }
        return nil
    }
}

/// Coloured chips: each metric now vs your usual daytime value (color + arrow, so color is never the only signal).
struct LiveVsUsualChips: View {
    let items: [LiveChipItem]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("VS YOUR USUAL DAYTIME").font(.caption2.weight(.bold)).tracking(1).foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(items) { chip($0) }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func chip(_ i: LiveChipItem) -> some View {
        let tint: Color = i.color == .primary ? Color.secondary : i.color
        return VStack(alignment: .leading, spacing: 2) {
            Text(i.name.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            HStack(spacing: 4) {
                Text(i.value).font(.headline.weight(.bold)).monospacedDigit().foregroundStyle(tint)
                if let a = i.arrow { Image(systemName: a).font(.caption.weight(.bold)).foregroundStyle(tint) }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(tint.opacity(0.35), lineWidth: 1))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(i.name + " " + i.value + ", " + i.words)
    }
}

// MARK: explanations

/// A row of "Strain ⓘ  Calories ⓘ …" for panels that cover several metrics.
struct LiveInfoStrip: View {
    let metrics: [MetricInfo]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(metrics) { m in
                    HStack(spacing: 4) {
                        Text(m.info.title).font(.caption.weight(.semibold))
                        MetricInfoButton(m).font(.caption)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Theme.card, in: Capsule())
                }
            }
        }
    }
}

/// Expandable "About …" card with the plain-language explanation from MetricInfo.
struct LiveAbout: View {
    let metric: MetricInfo
    @State private var open = false
    init(_ metric: MetricInfo) { self.metric = metric }

    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            content.padding(.top, 8)
        } label: {
            Label("About " + metric.info.title.lowercased(), systemImage: "info.circle")
                .font(.subheadline.weight(.semibold))
        }
        .tint(.secondary)
        .padding()
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
    }

    private var content: some View {
        let i = metric.info
        return VStack(alignment: .leading, spacing: 10) {
            row("What it is", i.what)
            row("Why it matters", i.why)
            row("What's good", i.good)
            row("How to improve", i.improve)
            if let l = i.live { row("When it's measured", l) }
        }
    }

    private func row(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.footnote.weight(.semibold))
            Text(text).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: metric panel

/// One metric: current value, 1-hour average, range and a 60-minute chart you can scrub with a finger.
/// Never blank: shows the last known reading with an "updating" note while a new one is being computed.
struct MetricPanel: View {
    let title: String
    let unit: String
    let metric: LiveStats.Metric
    let decimals: Int
    let color: Color
    let note: String
    let info: MetricInfo
    var freshness: LiveFreshness = .current
    /// Shown in the chart card only if there has never been a reading.
    var emptyText: String = "Waiting for band data…"
    var nowOverride: Double? = nil
    var valueColor: Color? = nil
    var averageColor: Color? = nil
    /// Words that go with the color of the "now" value (e.g. "above your usual (62 ms)").
    var legend: String? = nil
    /// Your usual daytime value, drawn as a dotted line on the chart.
    var usual: Double? = nil

    private func f(_ v: Double?) -> String { v.map { String(format: "%.\(decimals)f", $0) } ?? "–" }

    var body: some View {
        VStack(spacing: 16) {
            LivePanelHeader(title: title, info: info, live: freshness.note == nil && !metric.points.isEmpty)
            hero
            boxes
            chartCard
            Text(note).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            LiveAbout(info)
        }
    }

    private var hero: some View {
        let value = nowOverride ?? metric.latest
        let suffix = (nowOverride != nil || freshness.note == nil) ? " · now" : " · last reading"
        return VStack(spacing: 4) {
            Text(f(value))
                .font(.system(size: 76, weight: .heavy, design: .rounded)).monospacedDigit()
                .foregroundStyle(valueColor ?? .primary)
                .contentTransition(.numericText())
                .animation(.snappy, value: value)
                .lineLimit(1).minimumScaleFactor(0.5)
            Text(unit + suffix).font(.headline).foregroundStyle(.secondary)
            if let legend {
                HStack(spacing: 6) {
                    Circle().fill(valueColor ?? color).frame(width: 8, height: 8)
                    Text(legend).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .padding(.top, 2)
            }
            if let n = freshness.note { LiveUpdatingLabel(text: n).padding(.top, 4) }
        }
        .padding(.vertical, 22).padding(.horizontal)
        .frame(maxWidth: .infinity)
        .background(LiveGlowCard(tint: color))
    }

    private var boxes: some View {
        HStack {
            box(freshness.old ? "Average" : "1-hour average", f(metric.average),
                color: metric.average == nil ? nil : averageColor)
            box("Lowest", f(metric.low))
            box("Highest", f(metric.high))
        }
    }

    private var chartCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased() + (freshness.old ? " · LAST HOUR OF DATA" : " · LAST 60 MIN"))
                .font(.caption.weight(.bold)).tracking(1).foregroundStyle(.secondary)
            if metric.points.isEmpty {
                LiveEmptyChart(text: emptyText).frame(height: 180)
            } else {
                LiveMetricChart(title: title, unit: unit, points: metric.points, decimals: decimals,
                                color: color, average: metric.average, usual: usual)
                    .frame(height: 180)
                Text(usual == nil ? "Dashed: 1-hour average · drag to read values"
                                  : "Dashed: 1-hour average · green dotted: your usual · drag to read values")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding()
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
    }

    private func box(_ name: String, _ value: String, color: Color? = nil) -> some View {
        VStack(spacing: 4) {
            Text(value).font(.title3.weight(.bold)).monospacedDigit().foregroundStyle(color ?? .primary)
            Text(name).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
    }
}

/// A scrubbable line chart of per-minute points, with a soft gradient under the line.
struct LiveMetricChart: View {
    let title: String
    let unit: String
    let points: [LiveStats.Point]
    let decimals: Int
    let color: Color
    let average: Double?
    let usual: Double?

    @State private var selection: Date?

    var body: some View {
        let picked = ChartScrub.nearest(points, to: selection) { $0.date }
        let bubble: String = picked.map { bubbleText($0) } ?? ""
        let floor: Double = points.map(\.value).min() ?? 0
        return Chart {
            ForEach(points) { p in
                AreaMark(x: .value("Time", p.date), yStart: .value("Base", floor), yEnd: .value(title, p.value))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(LinearGradient(colors: [color.opacity(0.35), color.opacity(0.0)],
                                                    startPoint: .top, endPoint: .bottom))
                LineMark(x: .value("Time", p.date), y: .value(title, p.value))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(color)
                    .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round))
            }
            if let avg = average {
                RuleMark(y: .value("Average", avg))
                    .foregroundStyle(.secondary)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }
            if let u = usual {
                RuleMark(y: .value("Usual", u))
                    .foregroundStyle(Theme.green.opacity(0.7))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [1, 3]))
            }
            if let p = picked {
                ScrubMarker(x: p.date, y: p.value, text: bubble, color: color)
            }
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .chartScrub($selection)
    }

    private func bubbleText(_ p: LiveStats.Point) -> String {
        let time: String = ChartScrub.time(p.date)
        let value: String = String(format: "%.\(decimals)f", p.value)
        return time + " · " + value + " " + unit
    }
}

// MARK: blood oxygen

/// Blood oxygen is NOT live: the band measures it for ~30 s roughly every 20 minutes while you sleep.
/// Shows last night's readings as dots with times, the latest reading and when it was taken.
struct LiveSpO2Panel: View {
    @ObservedObject var stats: LiveStats
    let nights: [Night]
    @State private var selection: Date?

    private var night: Night? { nights.last { $0.isNap != true } }

    /// Typical ranges from MetricInfo: 95–100 normal, 90–94 occasional, under 90 worth noting. Not a diagnosis.
    static func color(_ v: Double) -> Color { v >= 95 ? Theme.green : v >= 90 ? Theme.yellow : Theme.red }

    var body: some View {
        VStack(spacing: 16) {
            LivePanelHeader(title: "Blood oxygen", info: .bloodOxygen)
            sleepOnlyBanner
            latestCard
            chartCard
            Text("Estimates from the band's optical sensor. Single low readings are often caused by movement or the band "
                 + "sitting loosely. This is not a medical device and not a diagnosis.")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            LiveAbout(.bloodOxygen)
        }
    }

    private var sleepOnlyBanner: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "moon.zzz.fill").font(.title2).foregroundStyle(Theme.sleep)
            VStack(alignment: .leading, spacing: 4) {
                Text("Measured during sleep only").font(.subheadline.weight(.semibold))
                Text("The band takes a reading of about 30 seconds roughly every 20 minutes while you're asleep. "
                     + "Optical oxygen readings need you to be still, and measuring all day would drain the battery, "
                     + "so there is no live value. You're seeing last night's readings.")
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Theme.sleep.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.sleep.opacity(0.3), lineWidth: 1))
    }

    @ViewBuilder private var latestCard: some View {
        if let last = stats.spo2.last {
            let tint = Self.color(last.value)
            VStack(spacing: 4) {
                Text(String(format: "%.0f", last.value))
                    .font(.system(size: 76, weight: .heavy, design: .rounded)).monospacedDigit()
                    .foregroundStyle(tint)
                Text("% · latest reading").font(.headline).foregroundStyle(.secondary)
                Text("Taken " + last.date.formatted(.dateTime.weekday(.wide).hour().minute()))
                    .font(.subheadline).foregroundStyle(.secondary)
                summaryRow.padding(.top, 10)
            }
            .padding(.vertical, 22).padding(.horizontal)
            .frame(maxWidth: .infinity)
            .background(LiveGlowCard(tint: tint))
        } else {
            VStack(spacing: 8) {
                Text(night?.spo2.map { String(format: "%.1f %%", $0) } ?? "–")
                    .font(.system(size: 56, weight: .heavy, design: .rounded)).monospacedDigit()
                Text(night?.spo2 == nil
                     ? "No blood-oxygen readings yet. They arrive after the band syncs a night of sleep."
                     : "Last night's average. Individual readings will appear after the next refresh.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .padding(.vertical, 22).padding(.horizontal)
            .frame(maxWidth: .infinity)
            .background(LiveGlowCard(tint: Theme.sleep))
        }
    }

    private var summaryRow: some View {
        let values = stats.spo2.map(\.value)
        let avg: Double? = values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
        return HStack {
            box("Night average", avg.map { String(format: "%.1f", $0) } ?? "–")
            box("Lowest", values.min().map { String(format: "%.0f", $0) } ?? "–")
            box("Readings", "\(values.count)")
            box("Dips", night?.spo2Dips.map(String.init) ?? "–")
        }
    }

    private var chartCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("LAST NIGHT · EACH DOT IS ONE READING").font(.caption.weight(.bold)).tracking(1)
                .foregroundStyle(.secondary)
            if stats.spo2.isEmpty {
                LiveEmptyChart(text: "No readings from last night yet.").frame(height: 200)
            } else {
                dotChart.frame(height: 200)
                Text("Green 95 %+ · yellow 90–94 % · red under 90 % · dashed line: 95 % · drag to read times")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding()
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
    }

    private var dotChart: some View {
        let points = stats.spo2
        let picked = ChartScrub.nearest(points, to: selection) { $0.date }
        let lowest: Double = points.map(\.value).min() ?? 90
        let lo: Double = min(88, (lowest - 2).rounded(.down))
        let bubble: String = picked.map { ChartScrub.time($0.date) + String(format: " · %.0f %%", $0.value) } ?? ""
        return Chart {
            RuleMark(y: .value("Typical", 95))
                .foregroundStyle(Theme.green.opacity(0.5))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
            ForEach(points) { p in
                PointMark(x: .value("Time", p.date), y: .value("SpO2", p.value))
                    .symbolSize(60)
                    .foregroundStyle(Self.color(p.value))
            }
            if let p = picked {
                ScrubMarker(x: p.date, y: p.value, text: bubble, color: Self.color(p.value))
            }
        }
        .chartYScale(domain: lo...100)
        .chartScrub($selection)
    }

    private func box(_ name: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.headline.weight(.bold)).monospacedDigit()
            Text(name).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
    }
}
