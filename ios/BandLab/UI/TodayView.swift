import SwiftUI

struct TodayView: View {
    @EnvironmentObject var link: BandLink
    @EnvironmentObject var engine: Engine

    private var night: Night? { engine.nights.last }
    private var prior: [Night] { Array(engine.nights.dropLast().suffix(30)) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    StatusChip()
                    HStack(spacing: 10) {
                        Dial(label: "Sleep", value: night?.sleepPerformance, max: 100, unit: "%",
                             color: Theme.sleepPerformance(night?.sleepPerformance))
                        Dial(label: "Recovery", value: night?.recovery, max: 100, unit: "%",
                             color: Theme.recovery(night?.recovery))
                        Dial(label: "Strain", value: night?.dayStrain, max: 21, unit: "", color: Theme.strain, decimals: 1)
                    }
                    if let n = night {
                        VStack(spacing: 0) {
                            MetricRow(name: "HRV", value: n.hrv, unit: "ms", base: avg(\.hrv), higherIsBetter: true)
                            MetricRow(name: "Resting heart rate", value: n.rhr, unit: "bpm", base: avg(\.rhr),
                                      higherIsBetter: false)
                            MetricRow(name: "Respiratory rate", value: n.respRate, unit: "/min", base: avg(\.respRate),
                                      decimals: 1, higherIsBetter: nil)
                            MetricRow(name: "Sleep", value: n.asleepMin / 60, unit: "h",
                                      base: prior.isEmpty ? nil : prior.map { $0.asleepMin / 60 }.reduce(0, +) / Double(prior.count),
                                      decimals: 1, higherIsBetter: true)
                            MetricRow(name: "Sleep need", value: n.sleepNeedMin / 60, unit: "h", base: nil, decimals: 1,
                                      higherIsBetter: nil)
                            MetricRow(name: "Skin temperature", value: n.skinTempDev, unit: "°C vs usual", base: nil,
                                      decimals: 1, signed: true, higherIsBetter: nil)
                            MetricRow(name: "Blood oxygen", value: n.spo2, unit: "%", base: avg(\.spo2), decimals: 1,
                                      higherIsBetter: true)
                            MetricRow(name: "Calories", value: n.calories, unit: "kcal", base: avg(\.calories),
                                      higherIsBetter: nil)
                        }
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
                        Text("Night of \(n.date.formatted(date: .abbreviated, time: .omitted)) · asleep "
                             + "\(Date(timeIntervalSince1970: TimeInterval(n.onset)).formatted(date: .omitted, time: .shortened))"
                             + " – \(n.date.formatted(date: .omitted, time: .shortened))")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        ContentUnavailableView("No nights yet", systemImage: "moon.zzz",
                                               description: Text("Wear the band tonight. Your first night appears after the morning sync."))
                    }
                }
                .padding()
            }
            .refreshable { link.syncNow(); engine.recompute() }
            .navigationTitle("Today")
        }
    }

    private func avg(_ key: KeyPath<Night, Double?>) -> Double? {
        let v = prior.compactMap { $0[keyPath: key] }
        return v.isEmpty ? nil : v.reduce(0, +) / Double(v.count)
    }
}

struct StatusChip: View {
    @EnvironmentObject var link: BandLink
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Circle().fill(link.status == .bluetoothOff || link.status == .searching ? .orange : .green)
                    .frame(width: 8, height: 8)
                Text(link.status.rawValue).font(.subheadline.weight(.semibold))
                Spacer()
                if let b = link.battery { Label("\(b)%", systemImage: "battery.50").font(.subheadline) }
            }
            if !link.syncNote.isEmpty { Text(link.syncNote).font(.caption).foregroundStyle(.secondary) }
            if let s = link.lastSync {
                Text("Last sync \(s.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
    }
}

struct Dial: View {
    let label: String
    let value: Double?
    let max: Double
    let unit: String
    let color: Color
    var decimals = 0

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                Circle().stroke(Theme.line, lineWidth: 9)
                Circle()
                    .trim(from: 0, to: CGFloat(min(1, (value ?? 0) / max)))
                    .stroke(color, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.6), value: value)
                Text(value.map { String(format: "%.\(decimals)f", $0) + unit } ?? "–")
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .monospacedDigit()
            }
            .frame(height: 96)
            Text(label.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

struct MetricRow: View {
    let name: String
    let value: Double?
    let unit: String
    let base: Double?
    var decimals = 0
    var signed = false
    let higherIsBetter: Bool?

    var body: some View {
        HStack {
            Text(name)
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(format(value) + " " + unit).font(.body.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(Theme.versusUsual(value, usual: base, higherIsBetter: higherIsBetter))
                if let base { Text("usual " + format(base)).font(.caption).foregroundStyle(.secondary).monospacedDigit() }
            }
            arrow.frame(width: 14)
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 0.5).padding(.leading, 14) }
    }

    private func format(_ v: Double?) -> String {
        guard let v else { return "–" }
        return String(format: signed ? "%+.\(decimals)f" : "%.\(decimals)f", v)
    }

    @ViewBuilder private var arrow: some View {
        if let v = value, let b = base, let good = higherIsBetter, abs(v - b) > 0.02 * abs(b) {
            let up = v > b
            Image(systemName: up ? "arrowtriangle.up.fill" : "arrowtriangle.down.fill")
                .font(.system(size: 9))
                .foregroundStyle(up == good ? Theme.green : Theme.red)
        } else {
            Color.clear
        }
    }
}
