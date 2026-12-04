import SwiftUI
import Charts

/// More › "Sex": start a session (it ends by itself), its stats, past sessions and what goes with your sex drive.
struct SexView: View {
    @ObservedObject private var s = SexSession.shared
    @State private var shown: SexSession.Record?
    private let timer = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                if s.running { runningCard } else { startCard }
                if !s.note.isEmpty && !s.running {
                    Text(s.note).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
                if let r = shown ?? s.last ?? s.history.last {
                    SectionHeader(r.id == s.history.last?.id ? "Last session" : "Session")
                    SexResultCard(r: r, usual: s.usual(excluding: r))
                }
                if s.history.count > 1 { historySection }
                DriveInsights()
            }
            .padding(.horizontal)
            .padding(.bottom, 24)
        }
        .screenBackground()
        .navigationTitle("Sex")
        .onReceive(timer) { _ in s.tick() }
        .onChange(of: s.last) { _, _ in shown = nil }
    }

    private var startCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Press start, then put the phone away. It ends by itself when your heart rate has gone up and settled back down for 3 minutes, and you get a notification with the stats.")
                .font(.subheadline).foregroundStyle(.secondary)
            Button {
                withAnimation(.snappy) { s.begin() }
            } label: {
                Label("Start", systemImage: "heart.fill")
                    .font(.headline.weight(.heavy)).frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent).tint(Theme.red)
            Text("Keep the band on and connected. Stats are estimates from heart rate and stay on this phone.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .cardStyle()
    }

    private var runningCard: some View {
        VStack(spacing: 10) {
            if let d = s.startDate {
                Text(d, style: .timer).font(Theme.number(52, .heavy)).monospacedDigit()
            }
            HStack(spacing: 24) {
                stat("Heart rate", s.currentHR.map { "\($0)" } ?? "–", "bpm")
                stat("Peak so far", s.peakSoFar.map { String(format: "%.0f", $0) } ?? "–", "bpm")
            }
            Text(s.stage).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            HStack {
                Button("Stop now") { s.stopNow() }.buttonStyle(.bordered)
                Button("Discard", role: .destructive) { s.cancel() }.buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity)
        .cardStyle(tint: Theme.red)
    }

    private func stat(_ name: String, _ v: String, _ unit: String) -> some View {
        VStack(spacing: 2) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(v).font(Theme.number(28, .heavy)).monospacedDigit()
                Text(unit).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader("Past sessions", trailing: "\(s.history.count)")
            ForEach(s.history.reversed()) { r in
                Button { withAnimation(.snappy) { shown = r } } label: {
                    HStack {
                        Text(r.start.formatted(.dateTime.weekday(.abbreviated).month().day().hour().minute()))
                        Spacer()
                        Text(SexSession.clock(r.minutes)).monospacedDigit()
                        Text(String(format: "%.0f bpm", r.peakHR)).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .font(.subheadline)
                }
                .buttonStyle(.plain)
                .contextMenu { Button("Delete", role: .destructive) { s.delete(r) } }
            }
            Text("Long-press a session to delete it.").font(.caption2).foregroundStyle(.secondary)
        }
        .cardStyle()
    }
}

struct SexResultCard: View {
    let r: SexSession.Record
    let usual: (minutes: Double, toPeak: Double, peak: Double, kcal: Double)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(r.start.formatted(.dateTime.weekday(.wide).month().day().hour().minute()))
                .font(.caption.weight(.bold)).foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 12) {
                tile("Lasted", SexSession.clock(r.minutes), usual.map { "usual " + SexSession.clock($0.minutes) })
                tile("Peak moment at", SexSession.clock(r.minutesToPeak), usual.map { "usual " + SexSession.clock($0.toPeak) })
                tile("Peak heart rate", String(format: "%.0f bpm", r.peakHR), usual.map { String(format: "usual %.0f", $0.peak) })
                tile("Average", String(format: "%.0f bpm", r.avgHR), String(format: "rest %.0f", r.rest))
                tile("Calories", String(format: "%.0f kcal", r.kcal), usual.map { String(format: "usual %.0f", $0.kcal) })
                tile("Strain", String(format: "%.1f", r.strain), StrainScale.category(r.strain))
            }
            Chart {
                ForEach(Array(r.curve.enumerated()), id: \.offset) { p in
                    LineMark(x: .value("min", Double(p.offset) * 0.25), y: .value("bpm", p.element))
                        .foregroundStyle(Theme.red).interpolationMethod(.catmullRom)
                }
                RuleMark(x: .value("peak", r.minutesToPeak))
                    .foregroundStyle(.white.opacity(0.4)).lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
            .chartYScale(domain: .automatic(includesZero: false))
            .chartXAxisLabel("minutes")
            .frame(height: 140)
            zones
            Text("“Peak moment” is when your heart rate was highest (10-second average): usually the climax, but it is an estimate from heart rate only. \(r.endedBy == "auto" ? "Ended automatically when your heart rate settled." : r.endedBy == "manual" ? "Stopped by you." : r.endedBy == "limit" ? "Stopped at the 90-minute limit." : "Ended when the band stopped sending.")")
                .font(.caption).foregroundStyle(.secondary)
        }
        .cardStyle()
    }

    private func tile(_ name: String, _ v: String, _ sub: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(v).font(Theme.number(22, .heavy)).monospacedDigit()
            if let sub { Text(sub).font(.caption2).foregroundStyle(.secondary) }
        }
    }

    private var zones: some View {
        let total = max(1, r.zoneSeconds.reduce(0, +))
        return VStack(alignment: .leading, spacing: 4) {
            Text("Heart-rate zones").font(.caption).foregroundStyle(.secondary)
            GeometryReader { g in
                HStack(spacing: 0) {
                    ForEach(0..<6, id: \.self) { z in
                        Rectangle().fill(HeartZones.color(z))
                            .frame(width: g.size.width * r.zoneSeconds[z] / total)
                    }
                }
            }
            .frame(height: 10).clipShape(Capsule())
            HStack(spacing: 10) {
                ForEach(1..<6, id: \.self) { z in
                    if r.zoneSeconds[z] >= 30 {
                        Text("Z\(z) \(Int(r.zoneSeconds[z] / 60)) min").font(.caption2).foregroundStyle(HeartZones.color(z))
                    }
                }
            }
        }
    }
}

/// What goes with a higher or lower sex drive: the 1-5 check-in answer against your numbers and habits.
struct DriveInsights: View {
    struct Row: Identifiable { let id = UUID(); let text: String; let diff: Double }

    private var data: (count: Int, avg: Double, rows: [Row]) {
        let checks = Store.shared.checkIns().filter { $0.drive != nil }
        guard !checks.isEmpty else { return (0, 0, []) }
        let drives = checks.map { Double($0.drive!) }
        let avg = drives.reduce(0, +) / Double(drives.count)
        guard checks.count >= 8 else { return (checks.count, avg, []) }
        var rows: [Row] = []
        // Yes/no habits from the same check-in (about the day before).
        for q in JournalQuestion.allCases where q != .sex {
            let yes = checks.filter { $0.answers[q.rawValue] == true }.map { Double($0.drive!) }
            let no = checks.filter { $0.answers[q.rawValue] != true }.map { Double($0.drive!) }
            guard yes.count >= 3, no.count >= 3 else { continue }
            let d = yes.reduce(0, +) / Double(yes.count) - no.reduce(0, +) / Double(no.count)
            rows.append(Row(text: q.short, diff: d))
        }
        // That morning's recovery and sleep: top half vs bottom half.
        let nights = Engine.shared.nights
        let byDay = Dictionary(nights.map { (SexSession.dayString($0.date), $0) }, uniquingKeysWith: { a, _ in a })
        func split(_ name: String, _ f: (Night) -> Double?) {
            let pairs = checks.compactMap { c -> (Double, Double)? in
                guard let n = byDay[c.day], let v = f(n) else { return nil }
                return (v, Double(c.drive!))
            }.sorted { $0.0 < $1.0 }
            guard pairs.count >= 8 else { return }
            let h = pairs.count / 2
            let lo = pairs.prefix(h).map(\.1), hi = pairs.suffix(h).map(\.1)
            rows.append(Row(text: name, diff: hi.reduce(0, +) / Double(hi.count) - lo.reduce(0, +) / Double(lo.count)))
        }
        split("Higher recovery", \.recovery)
        split("More sleep", { $0.asleepMin > 0 ? $0.asleepMin : nil })
        split("Higher HRV", \.hrv)
        split("Harder day before (strain)", \.dayStrain)
        return (checks.count, avg, rows.filter { abs($0.diff) >= 0.2 }.sorted { abs($0.diff) > abs($1.diff) })
    }

    var body: some View {
        let d = data
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader("Sex drive")
            if d.count == 0 {
                Text("Rate your sex drive (1-5) in the morning check-in. After about 8 mornings this shows what goes with a higher or lower drive.")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                Text(String(format: "Average %.1f / 5 over %d mornings.", d.avg, d.count)).font(.subheadline)
                if d.count < 8 {
                    Text("\(8 - d.count) more check-ins until patterns show up.").font(.caption).foregroundStyle(.secondary)
                } else if d.rows.isEmpty {
                    Text("Nothing clearly moves it yet.").font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(d.rows) { r in
                        HStack {
                            Text(r.text)
                            Spacer()
                            Text(String(format: "%+.1f", r.diff)).monospacedDigit()
                                .foregroundStyle(r.diff > 0 ? Theme.green : Theme.red)
                        }
                        .font(.subheadline)
                    }
                    Text("Difference in your average drive (1-5 scale). Patterns, not proof.").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .cardStyle()
    }
}
