import Charts
import SwiftUI
import Whoop5Protocol

/// The last hour of band data, refreshed every 30 s while the Live screen is open (the band is synced every minute
/// meanwhile, so skin temperature, breathing and motion are at most ~1–2 minutes old).
final class LiveStats: ObservableObject {
    struct Point: Identifiable { let id = UUID(); let date: Date; let value: Double }
    struct Metric {
        var points: [Point] = []
        var latest: Double? { points.last?.value }
        var average: Double? { points.isEmpty ? nil : points.map(\.value).reduce(0, +) / Double(points.count) }
        var low: Double? { points.map(\.value).min() }
        var high: Double? { points.map(\.value).max() }
    }

    @Published var hr = Metric()
    @Published var hrv = Metric()
    @Published var resp = Metric()
    @Published var skin = Metric()
    @Published var motion = Metric()
    @Published var stress = Metric()
    @Published var stepsLastHour: Int?
    @Published var state: String?
    @Published var newest: Date?
    /// Your usual awake day (Baselines.Daytime); every live color compares with this.
    @Published var daytime: Baselines.Daytime? = Baselines.daytime
    private var timer: Timer?
    private var observer: NSObjectProtocol?

    func start() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.refresh() }
        if observer == nil {
            observer = NotificationCenter.default.addObserver(forName: .baselinesUpdated, object: nil, queue: .main) {
                [weak self] _ in self?.daytime = Baselines.daytime
            }
        }
        Baselines.refreshDaytimeIfNeeded()
    }

    func stop() { timer?.invalidate(); timer = nil }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    func refresh() {
        DispatchQueue.global(qos: .userInitiated).async {
            let now = Int(Date().timeIntervalSince1970)
            let rows = Engine.load(from: now - 3600, to: now)
            var hr = Metric(), hrv = Metric(), resp = Metric(), skin = Metric(), motion = Metric(), stress = Metric()
            for s in Stress.minutes(rows[...], nights: Engine.shared.nights) {
                if let v = s.value { stress.points.append(Point(date: s.date, value: v)) }
            }
            var byMinute: [Int: [(RecordHeader, R18)]] = [:]
            for r in rows { byMinute[Int(r.0.unix) / 60, default: []].append(r) }
            let minutes = byMinute.keys.sorted()
            for m in minutes {
                let rs = byMinute[m]!
                let d = Date(timeIntervalSince1970: TimeInterval(m * 60))
                let hrs = rs.map { Double($0.1.heartRate) }.filter { (25...230).contains($0) }
                if !hrs.isEmpty { hr.points.append(Point(date: d, value: hrs.reduce(0, +) / Double(hrs.count))) }
                let temps = rs.compactMap { $0.1.skinTempC }
                if !temps.isEmpty { skin.points.append(Point(date: d, value: temps.reduce(0, +) / Double(temps.count))) }
                let acc = rs.map { Double($0.1.dynamicAccelG) }.filter { $0.isFinite && $0 >= 0 && $0 < 16 }
                if !acc.isEmpty { motion.points.append(Point(date: d, value: acc.reduce(0, +) / Double(acc.count))) }
            }
            // HRV: rolling 5-minute RMSSD, one point per minute
            for m in minutes {
                let rr = (m - 4...m).flatMap { byMinute[$0]?.flatMap { $0.1.rrMs } ?? [] }
                if let v = Whoop5Experimental.rmssdMs(rr) {
                    hrv.points.append(Point(date: Date(timeIntervalSince1970: TimeInterval(m * 60)), value: v))
                }
            }
            // Breathing: one estimate per minute of beat-to-beat data
            let firstT = rows.first.map { Int($0.0.unix) } ?? now
            for w in Whoop5Experimental.respiratoryRate(rows.flatMap { $0.1.rrMs }) {
                if let b = w.breathsPerMin, (w.peakFraction ?? 0) > 0.1 {
                    resp.points.append(Point(date: Date(timeIntervalSince1970: TimeInterval(firstT) + w.endS), value: b))
                }
            }
            var steps = 0, prev: Int? = nil
            for (_, r) in rows {
                let c = Int(r.stepCounter)
                if let p = prev, c > p, c - p < 400 { steps += c - p }
                prev = c
            }
            // Without band history (token lock), fall back to the live heart-rate stream for HR and HRV.
            if hr.points.isEmpty {
                let live = Store.shared.liveHR(from: now - 3600, to: now)
                var mins: [Int: [Int]] = [:]
                for s in live { mins[s.unix / 60, default: []].append(s.hr) }
                for m in mins.keys.sorted() {
                    let v = mins[m]!
                    hr.points.append(Point(date: Date(timeIntervalSince1970: TimeInterval(m * 60)),
                                           value: Double(v.reduce(0, +)) / Double(v.count)))
                }
            }
            let newest = rows.last.map { Date(timeIntervalSince1970: TimeInterval($0.0.unix)) }
            let state = rows.last.map { $0.1.bandState.capitalized }
            DispatchQueue.main.async {
                self.hr = hr; self.hrv = hrv; self.resp = resp; self.skin = skin; self.motion = motion
                self.stress = stress
                self.stepsLastHour = rows.isEmpty ? nil : steps
                self.newest = newest; self.state = state
                self.daytime = Baselines.daytime
            }
        }
    }
}

struct LiveView: View {
    @EnvironmentObject var link: BandLink
    @EnvironmentObject var engine: Engine
    @StateObject private var stats = LiveStats()
    @State private var tab = Tab.heart

    enum Tab: String, CaseIterable, Identifiable {
        case heart = "Heart", strain = "Strain", stress = "Stress", hrv = "HRV", breath = "Breathing",
             skin = "Skin temp", move = "Movement"
        var id: String { rawValue }
    }

    struct Sample: Identifiable { let id = UUID(); let t: Date; let hr: Int }
    @State private var samples: [Sample] = []
    @State private var heartSelection: Date?

    private var zone: (Int, Color) {
        guard let hr = link.liveHR else { return (0, .gray) }
        let z = HeartZones.zone(Double(hr), nights: engine.nights)
        return (z, HeartZones.color(z))
    }

    // Everything on this screen compares with your usual DAYTIME average (awake, not exercising, last 14 days).
    private var hrvNow: Double? { link.liveRMSSD ?? stats.hrv.latest }
    private func verdict(_ v: Double?, _ k: LiveColors.Kind) -> LiveColors.Verdict {
        LiveColors.verdict(v, k, daytime: stats.daytime)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Tab.allCases) { t in
                                Text(t.rawValue)
                                    .font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 14).padding(.vertical, 8)
                                    .background(tab == t ? Theme.accent : Theme.card, in: Capsule())
                                    .foregroundStyle(tab == t ? .white : .primary)
                                    .onTapGesture { withAnimation(.snappy) { tab = t } }
                            }
                        }
                    }

                    switch tab {
                    case .heart: heart
                    case .strain: LiveStrainPanel()
                    case .stress:
                        MetricPanel(title: "Stress", unit: Stress.label(stats.stress.latest), metric: stats.stress,
                                    decimals: 0, color: Stress.color(stats.stress.latest),
                                    note: Stress.baselineLine(engine.nights) + "\n\n" + Stress.explanation,
                                    valueColor: Stress.color(stats.stress.latest),
                                    averageColor: Stress.color(stats.stress.average),
                                    legend: stressLegend,
                                    usual: LiveColors.usual(.stress, stats.daytime))
                        NavigationLink { BreatheView(keepLiveOnExit: true) } label: {
                            Label("Breathe", systemImage: "wind")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(Theme.accent, in: RoundedRectangle(cornerRadius: 12))
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                    case .hrv:
                        MetricPanel(title: "Heart rate variability", unit: "ms", metric: stats.hrv, decimals: 0,
                                    color: verdict(hrvNow, .hrv).color,
                                    note: "Rolling 5-minute RMSSD from beat-to-beat intervals. Highest when you're calm and still. "
                                        + LiveColors.footnote,
                                    nowOverride: link.liveRMSSD,
                                    valueColor: verdict(hrvNow, .hrv).color,
                                    averageColor: verdict(stats.hrv.average, .hrv).color,
                                    legend: verdict(hrvNow, .hrv).words,
                                    usual: LiveColors.usual(.hrv, stats.daytime))
                    case .breath:
                        MetricPanel(title: "Respiratory rate", unit: "/min", metric: stats.resp, decimals: 1,
                                    color: verdict(stats.resp.latest, .breathing).color,
                                    note: "Breaths per minute, read from the rhythm in your heartbeat. Most reliable while still. "
                                        + LiveColors.footnote,
                                    valueColor: verdict(stats.resp.latest, .breathing).color,
                                    averageColor: verdict(stats.resp.average, .breathing).color,
                                    legend: verdict(stats.resp.latest, .breathing).words,
                                    usual: LiveColors.usual(.breathing, stats.daytime))
                    case .skin:
                        MetricPanel(title: "Skin temperature", unit: "°C", metric: stats.skin, decimals: 2,
                                    color: verdict(stats.skin.latest, .skin).color,
                                    note: "Wrist skin temperature, updated about every minute while this screen is open. "
                                        + "Within 0.5 °C of your usual daytime temperature counts as normal; it also "
                                        + "changes with the room. " + LiveColors.footnote,
                                    valueColor: verdict(stats.skin.latest, .skin).color,
                                    averageColor: verdict(stats.skin.average, .skin).color,
                                    legend: verdict(stats.skin.latest, .skin).words,
                                    usual: LiveColors.usual(.skin, stats.daytime))
                    case .move:
                        MetricPanel(title: "Movement", unit: "g", metric: stats.motion, decimals: 3, color: Theme.accent,
                                    note: movementNote,
                                    valueColor: verdict(stats.motion.latest, .movement).color,
                                    averageColor: verdict(stats.motion.average, .movement).color,
                                    legend: verdict(stats.motion.latest, .movement).words,
                                    usual: LiveColors.usual(.movement, stats.daytime))
                    }
                }
                .padding()
            }
            .navigationTitle("Live")
            .onAppear { link.setLive(true); link.syncNow(); stats.start(); DayTracker.shared.refresh() }
            .onDisappear { link.setLive(false); stats.stop() }
            .onReceive(link.$liveHR.compactMap { $0 }) { hr in
                samples.append(Sample(t: Date(), hr: hr))
                if samples.count > 600 { samples.removeFirst(samples.count - 600) }
            }
        }
    }

    // The original live heart screen, plus the last-hour summary of everything.
    private var heart: some View {
        VStack(spacing: 18) {
            VStack(spacing: 4) {
                Text(link.liveHR.map(String.init) ?? "--")
                    .font(.system(size: 96, weight: .bold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(link.liveHR == nil ? Color.primary : zone.1)
                    .contentTransition(.numericText())
                    .animation(.snappy, value: link.liveHR)
                Text("bpm · zone \(zone.0)").font(.headline).foregroundStyle(zone.1)
                zoneLegend
                heartVerdict
            }
            .padding(.top, 6)

            HStack {
                stat("HRV (rolling)", link.liveRMSSD.map { String(format: "%.0f ms", $0) } ?? "–",
                     color: verdict(link.liveRMSSD, .hrv).color)
                stat("Beat-to-beat", link.liveRR.isEmpty ? "–" : link.liveRR.map(String.init).joined(separator: ", ") + " ms")
            }

            heartChart
                .frame(height: 170)
                .padding()
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))

            lastHour
        }
    }

    private var stressLegend: String? {
        guard let avg = stats.stress.average else { return nil }
        return "1-hour average: " + Stress.label(avg).lowercased() + " · " + verdict(avg, .stress).words
    }

    private var movementNote: String {
        var t = "Average motion intensity per minute"
        if let s = stats.stepsLastHour { t += " · \(s) steps in the last hour" }
        if let st = stats.state { t += " · band state: \(st)" }
        return t + ". " + LiveColors.footnote
    }

    /// Live heart rate vs your usual daytime heart rate, in words (the number itself is colored by zone).
    private var heartVerdict: some View {
        let v = verdict(link.liveHR.map(Double.init), .heartRate)
        return HStack(spacing: 6) {
            Circle().fill(v.color).frame(width: 8, height: 8)
            Text(v.words).font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(.top, 2)
    }

    /// Live heart rate; drag a finger across it to read the exact value and time.
    private var heartChart: some View {
        let picked = Scrub.nearest(samples, to: heartSelection) { $0.t }
        let lineColor = link.liveHR == nil ? Theme.red : zone.1
        return Chart {
            ForEach(samples) { s in
                LineMark(x: .value("Time", s.t), y: .value("HR", s.hr))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(lineColor)
            }
            if let p = picked {
                RuleMark(x: .value("Selected", p.t))
                    .foregroundStyle(Color.white.opacity(0.4))
                    .annotation(position: .top, spacing: 2,
                                overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        ScrubBubble(value: "\(p.hr) bpm", time: p.t, seconds: true)
                    }
                PointMark(x: .value("Time", p.t), y: .value("HR", p.hr))
                    .foregroundStyle(lineColor)
            }
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .chartXSelection(value: $heartSelection)
    }

    private var lastHour: some View {
        let hrV = verdict(stats.hr.average, .heartRate), hrvV = verdict(stats.hrv.average, .hrv)
        let respV = verdict(stats.resp.average, .breathing), skinV = verdict(stats.skin.average, .skin)
        let stressV = verdict(stats.stress.average, .stress)
        let stressNote = stats.stress.average.map { Stress.label($0).lowercased() + " · " + stressV.words }
        return VStack(alignment: .leading, spacing: 10) {
            Text("LAST HOUR").font(.caption.weight(.bold)).tracking(1).foregroundStyle(.secondary)
            hourRow("Heart rate", stats.hr, "bpm", 0, color: hrV.color, note: hrV.words)
            hourRow("HRV", stats.hrv, "ms", 0, color: hrvV.color, note: hrvV.words)
            hourRow("Breathing", stats.resp, "/min", 1, color: respV.color, note: respV.words)
            hourRow("Skin temperature", stats.skin, "°C", 2, color: skinV.color, note: skinV.words)
            hourRow("Stress", stats.stress, "/100", 0, color: Stress.color(stats.stress.average), note: stressNote)
            HStack {
                Text("Steps"); Spacer()
                Text(stats.stepsLastHour.map(String.init) ?? "–").fontWeight(.semibold).monospacedDigit()
            }
            Text(LiveColors.footnote + " The big heart-rate number is colored by zone.")
                .font(.caption).foregroundStyle(.secondary)
            if let n = stats.newest {
                Text("Band data up to " + n.formatted(date: .omitted, time: .shortened))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding()
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
    }

    /// Zone key under the big number, so the color is never the only signal.
    private var zoneLegend: some View {
        HStack(spacing: 10) {
            ForEach(1...5, id: \.self) { z in
                HStack(spacing: 3) {
                    Circle().fill(HeartZones.color(z)).frame(width: 7, height: 7)
                    Text("\(z)").font(.caption2.weight(z == zone.0 ? .bold : .regular))
                        .foregroundStyle(z == zone.0 ? Color.primary : Color.secondary)
                }
            }
            Text("zones · % of heart-rate reserve").font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func hourRow(_ name: String, _ m: LiveStats.Metric, _ unit: String, _ d: Int,
                         color: Color = .primary, note: String? = nil) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                if let note { Text(note).font(.caption2).foregroundStyle(.secondary) }
            }
            Spacer()
            Text(m.average.map { String(format: "%.\(d)f %@", $0, unit) } ?? "–").fontWeight(.semibold).monospacedDigit()
                .foregroundStyle(m.average == nil ? Color.primary : color)
            Text(m.low.map { l in String(format: "%.\(d)f–%.\(d)f", l, m.high ?? l) } ?? "")
                .font(.caption).foregroundStyle(.secondary).monospacedDigit().frame(minWidth: 70, alignment: .trailing)
        }
    }

    private func stat(_ name: String, _ value: String, color: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
                .foregroundStyle(color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
    }
}

/// One metric: current value, 1-hour average, range and a 60-minute chart you can scrub with a finger.
struct MetricPanel: View {
    let title: String
    let unit: String
    let metric: LiveStats.Metric
    let decimals: Int
    let color: Color
    let note: String
    var nowOverride: Double? = nil
    var valueColor: Color? = nil
    var averageColor: Color? = nil
    /// Words that go with the color of the "now" value (e.g. "above your usual (62 ms)").
    var legend: String? = nil
    /// Your usual daytime value, drawn as a dotted line on the chart.
    var usual: Double? = nil

    @State private var selection: Date?

    private func f(_ v: Double?) -> String { v.map { String(format: "%.\(decimals)f", $0) } ?? "–" }

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 2) {
                Text(f(nowOverride ?? metric.latest))
                    .font(.system(size: 72, weight: .bold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(valueColor ?? .primary)
                Text(unit + " · now").font(.headline).foregroundStyle(.secondary)
                if let legend {
                    HStack(spacing: 6) {
                        Circle().fill(valueColor ?? color).frame(width: 8, height: 8)
                        Text(legend).font(.subheadline).foregroundStyle(.secondary)
                    }
                    .padding(.top, 2)
                }
            }
            HStack {
                box("1-hour average", f(metric.average), color: metric.average == nil ? nil : averageColor)
                box("Lowest", f(metric.low))
                box("Highest", f(metric.high))
            }
            VStack(alignment: .leading) {
                Text(title.uppercased() + " · LAST 60 MIN").font(.caption.weight(.bold)).tracking(1).foregroundStyle(.secondary)
                if metric.points.isEmpty {
                    Text("Waiting for band data…").font(.footnote).foregroundStyle(.secondary).frame(height: 180)
                } else {
                    chart.frame(height: 180)
                    Text(usual == nil ? "Dashed: 1-hour average · drag to read values"
                                      : "Dashed: 1-hour average · green dotted: your usual · drag to read values")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            .padding()
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
            Text(note).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
    }

    private var chart: some View {
        let picked = Scrub.nearest(metric.points, to: selection) { $0.date }
        return Chart {
            ForEach(metric.points) { p in
                LineMark(x: .value("Time", p.date), y: .value(title, p.value))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(color)
            }
            if let avg = metric.average {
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
                RuleMark(x: .value("Selected", p.date))
                    .foregroundStyle(Color.white.opacity(0.4))
                    .annotation(position: .top, spacing: 2,
                                overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        ScrubBubble(value: f(p.value) + " " + unit, time: p.date)
                    }
                PointMark(x: .value("Time", p.date), y: .value(title, p.value))
                    .foregroundStyle(color)
            }
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .chartXSelection(value: $selection)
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

/// Live values vs your usual DAYTIME average (Baselines.Daytime), always as color + words so color is never the
/// only signal: "normal for you", "above your usual", "below your usual".
enum LiveColors {
    enum Kind { case heartRate, hrv, breathing, skin, movement, stress }
    struct Verdict { let color: Color; let words: String }

    static let footnote = "Colors compare with your usual daytime average (awake and not exercising, last 14 days): "
        + "green = normal for you or better, yellow = a bit off, red = clearly off."

    /// The usual daytime value for a kind, once the baseline has at least 2 days.
    static func usual(_ k: Kind, _ d: Baselines.Daytime?) -> Double? {
        guard let d, d.days >= Baselines.minDaytimeDays else { return nil }
        switch k {
        case .heartRate: return d.hr
        case .hrv: return d.hrv
        case .breathing: return d.resp
        case .skin: return d.skin
        case .movement: return d.motion
        case .stress: return d.stress
        }
    }

    /// How far from usual still counts as normal (relative, except skin temperature and stress: absolute).
    private static func tolerance(_ k: Kind, usual u: Double) -> Double {
        switch k {
        case .heartRate: return 0.10 * abs(u)
        case .hrv: return 0.20 * abs(u)
        case .breathing: return 0.10 * abs(u)
        case .skin: return 0.5
        case .movement: return 0.5 * abs(u)
        case .stress: return 15
        }
    }

    /// Which direction is the good one (nil = neither: only "normal" is green).
    private static func higherIsBetter(_ k: Kind) -> Bool? {
        switch k {
        case .hrv: return true
        case .heartRate, .breathing, .stress: return false
        case .skin, .movement: return nil
        }
    }

    private static func format(_ v: Double, _ k: Kind) -> String {
        switch k {
        case .heartRate: return String(format: "%.0f bpm", v)
        case .hrv: return String(format: "%.0f ms", v)
        case .breathing: return String(format: "%.1f /min", v)
        case .skin: return String(format: "%.1f °C", v)
        case .movement: return String(format: "%.3f g", v)
        case .stress: return String(format: "%.0f", v)
        }
    }

    static func verdict(_ value: Double?, _ k: Kind, daytime d: Baselines.Daytime?) -> Verdict {
        guard let d, d.days >= Baselines.minDaytimeDays else {
            return Verdict(color: .primary, words: Baselines.learningText(d))
        }
        guard let u = usual(k, d) else { return Verdict(color: .primary, words: "no daytime usual for this yet") }
        let usualText = format(u, k)
        guard let v = value else { return Verdict(color: .primary, words: "your usual " + usualText) }
        let diff = v - u, tol = tolerance(k, usual: u)
        if abs(diff) <= tol { return Verdict(color: Theme.green, words: "normal for you (usual " + usualText + ")") }
        let up = diff > 0
        let words = (up ? "above your usual (" : "below your usual (") + usualText + ")"
        if k == .movement { return Verdict(color: Theme.accent, words: words) }      // more or less movement: neutral
        if let good = higherIsBetter(k), good == up { return Verdict(color: Theme.green, words: words) }
        return Verdict(color: abs(diff) <= 2 * tol ? Theme.yellow : Theme.red, words: words)
    }
}
