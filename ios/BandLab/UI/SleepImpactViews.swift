import SwiftUI
import Charts

private func levelColor(_ l: Int) -> Color { [Theme.green, Theme.green, Theme.yellow, .orange, Theme.red][max(0, min(4, l))] }
private func feelColor(_ deficit: Double) -> Color { deficit < 5 ? Theme.green : deficit < 10 ? Theme.yellow : deficit < 18 ? .orange : Theme.red }

/// Today card: how bad last night was and how the day will go. Taps into the full plan.
struct SleepImpactCard: View {
    @ObservedObject private var engine = Engine.shared

    var body: some View {
        if let r = SleepImpact.report(nights: engine.nights, naps: engine.naps) {
            NavigationLink { SleepImpactView() } label: {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Image(systemName: r.level >= 2 ? "battery.25" : "battery.100").foregroundStyle(levelColor(r.level))
                        Text(r.title).font(.headline.weight(.heavy)).foregroundStyle(levelColor(r.level))
                        Spacer()
                        Text(String(format: "%.1f of %.1f h", r.asleepH, r.needH)).font(.subheadline.weight(.bold)).monospacedDigit()
                    }
                    Text(r.verdict).font(.subheadline).multilineTextAlignment(.leading)
                    if r.level >= 1 { EnergyStrip(hours: r.hours) }
                    if r.level >= 1 {
                        Text("Tap for how to feel better").font(.caption.weight(.semibold)).foregroundStyle(Theme.accent)
                    }
                }
                .cardStyle(tint: r.level >= 2 ? levelColor(r.level) : nil)
            }
            .buttonStyle(.plain)
        }
    }
}

/// Coloured blocks, one per hour until bedtime: green normal → red very tired.
struct EnergyStrip: View {
    let hours: [SleepImpact.Hour]
    var body: some View {
        let now = Date()
        let shown = hours.filter { $0.time.addingTimeInterval(3600) > now }
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 2) {
                ForEach(shown) { h in
                    RoundedRectangle(cornerRadius: 2).fill(feelColor(h.deficit)).frame(height: 10)
                }
            }
            HStack {
                Text(shown.first.map { $0.time.formatted(date: .omitted, time: .shortened) } ?? "")
                Spacer()
                Text("bedtime")
            }
            .font(.caption2).foregroundStyle(.secondary)
        }
    }
}

/// The full plan: energy through the day vs a normal day, hour by hour, and what to do about it.
struct SleepImpactView: View {
    @ObservedObject private var engine = Engine.shared
    @ObservedObject private var link = BandLink.shared
    @State private var napNote = ""

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                if let r = SleepImpact.report(nights: engine.nights, naps: engine.naps) {
                    summary(r)
                    SectionHeader("Your energy today", trailing: "vs a normal day")
                    chart(r)
                    if !r.tips.isEmpty {
                        SectionHeader("How to feel better")
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(r.tips.enumerated()), id: \.offset) { p in
                                HStack(alignment: .top, spacing: 8) {
                                    Text("\(p.offset + 1)").font(.caption.weight(.heavy)).frame(width: 18, height: 18)
                                        .background(Circle().fill(Theme.cardHigh))
                                    Text(p.element).font(.subheadline)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .cardStyle()
                    }
                    if r.napWorthIt { napCard }
                    Text("Energy comes from the two-process model of alertness (sleep pressure that builds while you're awake and drains while you sleep, plus your body clock set from your usual sleep times), run on your real nights and naps of the last 4 days. It shows when and how much more tired than normal you'll be, not an exact score. Caffeine, light and stress move it too.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ContentUnavailableView("No night yet", systemImage: "moon.zzz",
                                           description: Text("This shows after this morning's sleep is synced."))
                }
            }
            .padding(.horizontal)
            .padding(.bottom, 24)
        }
        .screenBackground()
        .navigationTitle("Today's energy")
    }

    private func summary(_ r: SleepImpact.Report) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(r.title).font(.title2.weight(.heavy)).foregroundStyle(levelColor(r.level))
            Text(r.verdict).font(.subheadline)
            HStack(spacing: 18) {
                stat("Slept", String(format: "%.1f h", r.asleepH))
                stat("Needed", String(format: "%.1f h", r.needH))
                stat("Short, 3 nights", String(format: "%.1f h", r.debt3H))
                stat("Bed tonight", r.bed.formatted(date: .omitted, time: .shortened))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle(tint: levelColor(r.level))
    }

    private func stat(_ name: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(name).font(.caption2).foregroundStyle(.secondary)
            Text(v).font(.subheadline.weight(.bold)).monospacedDigit()
        }
    }

    private func chart(_ r: SleepImpact.Report) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Chart {
                ForEach(r.hours) { h in
                    LineMark(x: .value("time", h.time), y: .value("energy", h.normal), series: .value("s", "Normal day"))
                        .foregroundStyle(.white.opacity(0.35)).lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    LineMark(x: .value("time", h.time), y: .value("energy", h.energy), series: .value("s", "Today"))
                        .foregroundStyle(Theme.accent).lineStyle(StrokeStyle(lineWidth: 2.5))
                        .interpolationMethod(.catmullRom)
                }
                RuleMark(x: .value("now", Date())).foregroundStyle(.white.opacity(0.5))
                    .annotation(position: .top, alignment: .leading) { Text("now").font(.caption2).foregroundStyle(.secondary) }
                if let d = r.dip {
                    PointMark(x: .value("dip", d), y: .value("energy", r.hours.first { $0.time == d }?.energy ?? 0))
                        .foregroundStyle(Theme.red)
                        .annotation(position: .bottom) { Text("dip").font(.caption2).foregroundStyle(Theme.red) }
                }
            }
            .chartYScale(domain: 0...100)
            .chartYAxis { AxisMarks(values: [0, 50, 100]) { v in
                AxisGridLine()
                AxisValueLabel { Text(v.as(Int.self) == 100 ? "sharp" : v.as(Int.self) == 0 ? "exhausted" : "") }
            } }
            .frame(height: 180)
            HStack(spacing: 12) {
                Label("Today", systemImage: "minus").foregroundStyle(Theme.accent)
                Label("After a full night", systemImage: "minus").foregroundStyle(.secondary)
            }
            .font(.caption2)
            Divider().overlay(Theme.line)
            ForEach(r.hours.filter { $0.time.addingTimeInterval(3600) > Date() && Calendar.current.component(.hour, from: $0.time) % 2 == 0 }) { h in
                HStack {
                    Text(h.time.formatted(date: .omitted, time: .shortened)).monospacedDigit().frame(width: 76, alignment: .leading)
                    Circle().fill(feelColor(h.deficit)).frame(width: 8, height: 8)
                    Text(h.label)
                    Spacer()
                }
                .font(.footnote)
            }
        }
        .cardStyle()
    }

    private var napCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "powersleep").foregroundStyle(Theme.sleep)
                Text("Power nap").font(.headline)
            }
            Text("Lie down, then tap. The band buzzes you awake in 25 minutes (about 5 to fall asleep + 20 asleep), with an iPhone alarm as backup.")
                .font(.footnote).foregroundStyle(.secondary)
            Button {
                let at = Date().addingTimeInterval(25 * 60)
                let cfg = AlarmConfig.current
                link.setExtraAlarm(at: at, effects: cfg.effects, seconds: cfg.durationSeconds)
                napNote = "Wake-up set for \(at.formatted(date: .omitted, time: .shortened))."
                WakeGuard.shared.setExtraPhoneAlarm(at: at.addingTimeInterval(60)) { _ in }
            } label: {
                Label("Start 20-min nap", systemImage: "moon.zzz.fill").frame(maxWidth: .infinity).padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent).tint(Theme.sleep)
            if !napNote.isEmpty {
                HStack {
                    Text(napNote).font(.footnote)
                    Spacer()
                    Button("Cancel") {
                        link.cancelExtraAlarm(); WakeGuard.shared.cancelExtraPhoneAlarm(); napNote = ""
                    }
                    .font(.footnote)
                }
            }
        }
        .cardStyle()
    }
}
