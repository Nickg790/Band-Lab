import Charts
import SwiftUI

struct LiveView: View {
    @EnvironmentObject var link: BandLink
    struct Sample: Identifiable { let id = UUID(); let t: Date; let hr: Int }
    @State private var samples: [Sample] = []

    private var zone: (Int, Color) {
        guard let hr = link.liveHR else { return (0, .gray) }
        let p = Profile.current
        let rest = Engine.shared.nights.last?.rhr ?? 55
        let pct = (Double(hr) - rest) / (p.effectiveMaxHR - rest) * 100
        let z = [40.0, 60, 70, 80, 90].filter { pct >= $0 }.count
        let colors: [Color] = [.gray, .blue, .teal, .green, .orange, .red]
        return (z, colors[z])
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    VStack(spacing: 4) {
                        Text(link.liveHR.map(String.init) ?? "--")
                            .font(.system(size: 96, weight: .bold, design: .rounded)).monospacedDigit()
                            .contentTransition(.numericText())
                            .animation(.snappy, value: link.liveHR)
                        Text("bpm · zone \(zone.0)").font(.headline).foregroundStyle(zone.1)
                    }
                    .padding(.top, 10)

                    HStack {
                        stat("HRV (rolling)", link.liveRMSSD.map { String(format: "%.0f ms", $0) } ?? "–")
                        stat("Beat-to-beat", link.liveRR.isEmpty ? "–" : link.liveRR.map(String.init).joined(separator: ", ") + " ms")
                    }

                    Chart(samples) { s in
                        LineMark(x: .value("Time", s.t), y: .value("HR", s.hr))
                            .interpolationMethod(.monotone)
                            .foregroundStyle(Theme.accent)
                    }
                    .chartYScale(domain: .automatic(includesZero: false))
                    .frame(height: 180)
                    .padding()
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))

                    Text(link.dataChannel
                         ? "Streaming from the band's data channel and the standard heart-rate signal."
                         : "Standard heart-rate signal only (band data channel not open).")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .padding()
            }
            .navigationTitle("Live")
            .onAppear { link.setLive(true) }
            .onDisappear { link.setLive(false) }
            .onReceive(link.$liveHR.compactMap { $0 }) { hr in
                samples.append(Sample(t: Date(), hr: hr))
                if samples.count > 600 { samples.removeFirst(samples.count - 600) }
            }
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
