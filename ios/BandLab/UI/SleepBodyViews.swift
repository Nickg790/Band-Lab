import Charts
import SwiftUI
import Whoop5Protocol

/// Sleep detail sections: sleep position and restlessness.
struct SleepBodySections: View {
    let night: Night
    let prior: [Night]

    var body: some View {
        Section { SleepPositionView(night: night) } header: { SectionHeader("Sleep position") }
        if night.restlessMin != nil {
            Section { RestlessnessView(night: night, prior: prior) } header: { SectionHeader("Restlessness") }
        }
    }
}

private func positionColor(_ p: SleepPosition) -> Color {
    switch p {
    case .back: return Theme.accent
    case .left: return Theme.green
    case .right: return Theme.yellow
    case .stomach: return Color.purple
    case .unknown: return Color.gray
    }
}

private struct PositionSpan: Identifiable {
    let id: Int
    let start: Date
    let end: Date
    let position: SleepPosition
}

struct SleepPositionView: View {
    let night: Night

    private var spans: [PositionSpan] {
        guard let tl = night.positionTimeline, let s = night.positionStart else { return [] }
        var out: [PositionSpan] = []
        var i = 0
        while i < tl.count {
            var j = i
            while j + 1 < tl.count && tl[j + 1] == tl[i] { j += 1 }
            let p = SleepPosition(rawValue: tl[i]) ?? .unknown
            out.append(PositionSpan(id: i, start: Date(timeIntervalSince1970: TimeInterval(s + i * 30)),
                                    end: Date(timeIntervalSince1970: TimeInterval(s + (j + 1) * 30)), position: p))
            i = j + 1
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let t = night.positionTurns {
                DetailLine(name: "Position changes", value: "\(t)",
                           note: String(format: "%.1f per hour", Double(t) / max(1, night.inBedMin / 60)))
            }
            if !spans.isEmpty {
                Chart(spans) { s in
                    BarMark(xStart: .value("From", s.start), xEnd: .value("To", s.end), y: .value("Position", s.position.name))
                        .foregroundStyle(positionColor(s.position))
                }
                .chartLegend(.hidden)
                .frame(height: 150)
                minutesList
                dipsLine
            } else {
                Text("Teach the app your sleeping positions once (about 2 minutes) to see how long you spend on your back, sides and stomach — and whether blood-oxygen dips happen on your back.")
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            NavigationLink {
                PositionCalibrationView()
            } label: {
                Label(PositionCalibration.isCalibrated ? "Re-teach my positions" : "Teach my positions",
                      systemImage: "figure.fall")
            }
            Text("Read from which way your wrist faces, so it reflects how you usually hold your arm in each position. Typical: 10–30 position changes a night.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var minutesList: some View {
        let m = night.positionMinutes ?? [:]
        let total = max(1, m.values.reduce(0, +))
        ForEach(SleepPosition.allCases.filter { (m[$0.key] ?? 0) > 0 }) { p in
            DetailLine(name: p.name, value: durationText(m[p.key] ?? 0),
                       note: String(format: "%.0f%%", (m[p.key] ?? 0) / total * 100), color: positionColor(p))
        }
    }

    @ViewBuilder private var dipsLine: some View {
        if let d = night.dipsByPosition, !d.isEmpty {
            let text = SleepPosition.allCases.compactMap { p in d[p.key].map { "\(p.name) \($0)" } }.joined(separator: " · ")
            DetailLine(name: "Blood-oxygen dips by position", value: text, color: Theme.yellow)
        }
    }
}

struct RestlessnessView: View {
    let night: Night
    let prior: [Night]

    var body: some View {
        let usual = BodyHistory.mean(prior.suffix(30).compactMap(\.restlessPct))
        VStack(alignment: .leading, spacing: 8) {
            if let pct = night.restlessPct {
                DetailLine(name: "Restless time", value: String(format: "%.0f%%", pct),
                           note: usual.map { String(format: "usual %.0f%%", $0) },
                           color: color(pct, usual))
            }
            if let b = night.movementBursts {
                DetailLine(name: "Movement bursts", value: "\(b)",
                           note: String(format: "%.1f per hour", Double(b) / max(1, night.inBedMin / 60)))
            }
            Text("Minutes in bed with wrist movement (tossing, turning, fidgeting), even when you didn't fully wake. Lower is calmer sleep. Heat, caffeine, alcohol, stress and late meals usually raise it.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func color(_ v: Double, _ usual: Double?) -> Color {
        guard let u = usual else { return v <= 15 ? Theme.green : v <= 25 ? Theme.yellow : Theme.red }
        return v <= u * 1.1 ? Theme.green : v <= u * 1.35 ? Theme.yellow : Theme.red
    }
}

/// Recovery detail section: the morning stand-up heart-rate test.
struct StandUpSection: View {
    let night: Night
    let prior: [Night]

    var body: some View {
        Section {
            if let rise = night.standRise, let b = night.standBaseline, let p = night.standPeak {
                let usual = BodyHistory.mean(prior.suffix(30).compactMap(\.standRise))
                VStack(alignment: .leading, spacing: 8) {
                    DetailStatRow(stats: [
                        DetailStat(label: "Lying", value: String(format: "%.0f", b)),
                        DetailStat(label: "Peak", value: String(format: "%.0f", p)),
                        DetailStat(label: "Jump", value: String(format: "+%.0f", rise), color: color(rise, usual)),
                    ])
                    if let at = night.standAt {
                        DetailLine(name: "Got up at", value: Date(timeIntervalSince1970: TimeInterval(at)).formatted(date: .omitted, time: .shortened),
                                   note: night.standSecondsToPeak.map { "peak after \($0) s" })
                    }
                    if let u = usual {
                        DetailLine(name: "Your usual jump", value: String(format: "+%.0f bpm", u),
                                   note: String(format: "today %+.0f vs usual", rise - u), color: color(rise, usual))
                    } else {
                        Text("Your usual builds up over the next few mornings.").font(.caption).foregroundStyle(.secondary)
                    }
                    Text(StandUpTest.note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("Not measured yet this morning. It's taken automatically the first time you get up and walk after waking, once the band syncs.")
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        } header: { SectionHeader("Morning stand-up test") }
    }

    private func color(_ rise: Double, _ usual: Double?) -> Color {
        guard let u = usual else { return .primary }
        return rise <= u + 5 ? Theme.green : rise <= u + 10 ? Theme.yellow : Theme.red
    }
}

// MARK: - Teaching positions

/// Lie in each position for 30 s; the band buzzes when done. After the band syncs, the app averages the wrist's
/// gravity direction for that window and saves it. Then all nights are rescored with positions.
struct PositionCalibrationView: View {
    @EnvironmentObject var link: BandLink
    @EnvironmentObject var engine: Engine
    @State private var recording: SleepPosition?
    @State private var remaining = 0
    @State private var pending: [SleepPosition: (Int, Int)] = [:]
    @State private var saved = PositionCalibration.vectors
    @State private var note = ""
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private let order: [SleepPosition] = [.back, .left, .right, .stomach]

    var body: some View {
        List {
            Section {
                Text("For each position: tap it, put the phone down, and lie the way you normally sleep in that position — arm where you usually keep it — until the band buzzes (30 s).")
                    .font(.subheadline)
            }
            Section("Positions") {
                ForEach(order) { p in row(p) }
            }
            if !note.isEmpty { Section { Text(note).font(.footnote).foregroundStyle(.secondary) } }
            if !saved.isEmpty {
                Section {
                    Button("Clear taught positions", role: .destructive) {
                        PositionCalibration.vectors = [:]
                        saved = [:]
                    }
                }
            }
        }
        .navigationTitle("Teach my positions")
        .onReceive(timer) { _ in tick() }
        .onReceive(NotificationCenter.default.publisher(for: .bandSynced)) { _ in resolvePending() }
    }

    private func row(_ p: SleepPosition) -> some View {
        HStack {
            Text(p.name)
            Spacer()
            if recording == p {
                Text("\(remaining) s").monospacedDigit().foregroundStyle(Theme.accent)
            } else if pending[p] != nil {
                Text("waiting for band data…").font(.caption).foregroundStyle(.secondary)
            } else if saved[p] != nil {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.green)
            }
            Button(saved[p] == nil ? "Record" : "Redo") { start(p) }
                .buttonStyle(.bordered)
                .disabled(recording != nil)
        }
    }

    private func start(_ p: SleepPosition) {
        recording = p
        remaining = 35            // 5 s to lie down, then 30 s recorded
    }

    private func tick() {
        guard let p = recording else { return }
        remaining -= 1
        if remaining <= 0 {
            let end = Int(Date().timeIntervalSince1970)
            pending[p] = (end - 30, end)
            recording = nil
            link.buzz(effects: [16, 0x9E, 16], loops: 1)   // alert, 300 ms pause, alert
            note = "Got it. Fetching the band's data for that position…"
            link.requestSync()
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { resolvePending() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) { resolvePending() }
        }
    }

    /// Average wrist gravity direction over a window (nil until the band's data for it has synced).
    private static func averageGravity(from: Int, to: Int) -> [Double]? {
        var x = 0.0, y = 0.0, z = 0.0, n = 0
        for (_, r) in Engine.load(from: from, to: to) {
            let g = r.gravityG
            guard g.0.isFinite, g.1.isFinite, g.2.isFinite else { continue }
            x += Double(g.0); y += Double(g.1); z += Double(g.2); n += 1
        }
        return n >= 15 ? SleepBody.unit([x, y, z]) : nil
    }

    private func resolvePending() {
        let items = pending
        guard !items.isEmpty else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            var found: [SleepPosition: [Double]] = [:]
            for (p, w) in items {
                if let v = Self.averageGravity(from: w.0, to: w.1) { found[p] = v }
            }
            DispatchQueue.main.async { apply(found) }
        }
    }

    private func apply(_ found: [SleepPosition: [Double]]) {
        if found.isEmpty {
            let now = Int(Date().timeIntervalSince1970)
            if pending.values.contains(where: { now - $0.1 > 120 }) {
                note = "The band's data hasn't arrived yet — keep the app open near the band; it will finish on the next sync."
            }
            return
        }
        var v = PositionCalibration.vectors
        for (p, g) in found {
            v[p] = g
            pending[p] = nil
        }
        PositionCalibration.vectors = v
        saved = v
        if PositionCalibration.isCalibrated {
            note = "Saved. Rescoring your nights with positions…"
            engine.recompute(days: 30)
        } else {
            note = "Saved. Teach at least one more position."
        }
    }
}
