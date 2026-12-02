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
    private var timer: Timer?

    func start() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func stop() { timer?.invalidate(); timer = nil }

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
            }
        }
    }
}

struct LiveView: View {
    @EnvironmentObject var link: BandLink
    @StateObject private var stats = LiveStats()
    @State private var tab = Tab.heart

    enum Tab: String, CaseIterable, Identifiable {
        case heart = "Heart", strain = "Strain", stress = "Stress", hrv = "HRV", breath = "Breathing",
             skin = "Skin temp", move = "Movement"
        var id: String { rawValue }
    }

    struct Sample: Identifiable { let id = UUID(); let t: Date; let hr: Int }
    @State private var samples: [Sample] = []

    private var zone: (Int, Color) {
        guard let hr = link.liveHR else { return (0, .gray) }
        let p = Profile.current
        let rest = Engine.shared.nights.last?.rhr ?? 55
        let pct = (Double(hr) - rest) / (p.effectiveMaxHR - rest) * 100
        let z = [40.0, 60, 70, 80, 90].filter { pct >= $0 }.count
        let colors: [Color] = [.gray, .blue, .teal, Theme.green, Theme.yellow, Theme.red]
        return (z, colors[z])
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
                                    decimals: 0, color: Stress.color(stats.stress.average), note: Stress.explanation,
                                    valueColor: Stress.color(stats.stress.latest))
                    case .hrv:
                        MetricPanel(title: "Heart rate variability", unit: "ms", metric: stats.hrv, decimals: 0, color: Theme.accent,
                                    note: "Rolling 5-minute RMSSD from beat-to-beat intervals. Highest when you're calm and still.",
                                    nowOverride: link.liveRMSSD)
                    case .breath:
                        MetricPanel(title: "Respiratory rate", unit: "/min", metric: stats.resp, decimals: 1, color: Theme.sleep,
                                    note: "Breaths per minute, read from the rhythm in your heartbeat. Most reliable while still.")
                    case .skin:
                        MetricPanel(title: "Skin temperature", unit: "°C", metric: stats.skin, decimals: 2, color: Theme.yellow,
                                    note: "Wrist skin temperature, updated about every minute while this screen is open.")
                    case .move:
                        MetricPanel(title: "Movement", unit: "g", metric: stats.motion, decimals: 3, color: Theme.green,
                                    note: "Average motion intensity per minute"
                                        + (stats.stepsLastHour.map { " · \($0) steps in the last hour" } ?? "")
                                        + (stats.state.map { " · band state: \($0)" } ?? ""))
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
                    .contentTransition(.numericText())
                    .animation(.snappy, value: link.liveHR)
                Text("bpm · zone \(zone.0)").font(.headline).foregroundStyle(zone.1)
            }
            .padding(.top, 6)

            HStack {
                stat("HRV (rolling)", link.liveRMSSD.map { String(format: "%.0f ms", $0) } ?? "–")
                stat("Beat-to-beat", link.liveRR.isEmpty ? "–" : link.liveRR.map(String.init).joined(separator: ", ") + " ms")
            }

            Chart(samples) { s in
                LineMark(x: .value("Time", s.t), y: .value("HR", s.hr))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(Theme.red)
            }
            .chartYScale(domain: .automatic(includesZero: false))
            .frame(height: 170)
            .padding()
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))

            VStack(alignment: .leading, spacing: 10) {
                Text("LAST HOUR").font(.caption.weight(.bold)).tracking(1).foregroundStyle(.secondary)
                hourRow("Heart rate", stats.hr, "bpm", 0)
                hourRow("HRV", stats.hrv, "ms", 0)
                hourRow("Breathing", stats.resp, "/min", 1)
                hourRow("Skin temperature", stats.skin, "°C", 2)
                hourRow("Stress", stats.stress, "/100", 0)
                HStack {
                    Text("Steps"); Spacer()
                    Text(stats.stepsLastHour.map(String.init) ?? "–").fontWeight(.semibold).monospacedDigit()
                }
                if let n = stats.newest {
                    Text("Band data up to " + n.formatted(date: .omitted, time: .shortened))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding()
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private func hourRow(_ name: String, _ m: LiveStats.Metric, _ unit: String, _ d: Int) -> some View {
        HStack {
            Text(name)
            Spacer()
            Text(m.average.map { String(format: "%.\(d)f %@", $0, unit) } ?? "–").fontWeight(.semibold).monospacedDigit()
            Text(m.low.map { l in String(format: "%.\(d)f–%.\(d)f", l, m.high ?? l) } ?? "")
                .font(.caption).foregroundStyle(.secondary).monospacedDigit().frame(minWidth: 70, alignment: .trailing)
        }
    }

    private func stat(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
    }
}

/// One metric: current value, 1-hour average, range and a 60-minute chart.
struct MetricPanel: View {
    let title: String
    let unit: String
    let metric: LiveStats.Metric
    let decimals: Int
    let color: Color
    let note: String
    var nowOverride: Double? = nil
    var valueColor: Color? = nil

    private func f(_ v: Double?) -> String { v.map { String(format: "%.\(decimals)f", $0) } ?? "–" }

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 2) {
                Text(f(nowOverride ?? metric.latest))
                    .font(.system(size: 72, weight: .bold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(valueColor ?? .primary)
                Text(unit + " · now").font(.headline).foregroundStyle(.secondary)
            }
            HStack {
                box("1-hour average", f(metric.average))
                box("Lowest", f(metric.low))
                box("Highest", f(metric.high))
            }
            VStack(alignment: .leading) {
                Text(title.uppercased() + " · LAST 60 MIN").font(.caption.weight(.bold)).tracking(1).foregroundStyle(.secondary)
                if metric.points.isEmpty {
                    Text("Waiting for band data…").font(.footnote).foregroundStyle(.secondary).frame(height: 180)
                } else {
                    Chart(metric.points) { p in
                        LineMark(x: .value("Time", p.date), y: .value(title, p.value))
                            .interpolationMethod(.monotone)
                            .foregroundStyle(color)
                        if let avg = metric.average {
                            RuleMark(y: .value("Average", avg))
                                .foregroundStyle(.secondary)
                                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        }
                    }
                    .chartYScale(domain: .automatic(includesZero: false))
                    .frame(height: 180)
                }
            }
            .padding()
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
            Text(note).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
    }

    private func box(_ name: String, _ value: String) -> some View {
        VStack(spacing: 4) {
            Text(value).font(.title3.weight(.bold)).monospacedDigit()
            Text(name).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
    }
}
