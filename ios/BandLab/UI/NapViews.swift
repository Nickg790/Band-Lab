import SwiftUI

/// Naps the band picked up during this day (between this main sleep and the next one), shown on Today under Sleep.
/// A nap: under 3 h in bed, starting 09:00-20:00 or ending within 6 h of the main sleep (Engine.computeNights).
struct NapsCard: View {
    let night: Night
    @ObservedObject private var engine = Engine.shared

    private var naps: [Night] {
        let next = engine.nights.first { $0.onset > night.onset }?.onset ?? Int.max
        return engine.naps.filter { $0.onset > night.onset && $0.onset < next }.sorted { $0.onset < $1.onset }
    }

    var body: some View {
        let list = naps
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: "powersleep").foregroundStyle(Theme.sleep)
                    Text(list.count == 1 ? "Nap" : "\(list.count) naps").font(.subheadline.weight(.bold))
                    Spacer()
                    Text(String(format: "%.0f min asleep", list.reduce(0) { $0 + $1.asleepMin }))
                        .font(.subheadline.weight(.bold)).monospacedDigit()
                }
                ForEach(list) { n in
                    HStack {
                        Text("\(Self.time(n.onset))–\(Self.time(n.wake))")
                        Spacer()
                        Text(String(format: "%.0f min", n.asleepMin)).monospacedDigit()
                        if let d = n.deepMin, d >= 1 {
                            Text(String(format: "· %.0f deep", d)).foregroundStyle(.secondary).monospacedDigit()
                        }
                        if let h = n.hrv { Text(String(format: "· HRV %.0f", h)).foregroundStyle(.secondary).monospacedDigit() }
                    }
                    .font(.footnote)
                }
                Text("Found automatically from the band. Naps don't start a new day or change last night's scores.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .cardStyle()
        }
    }

    static func time(_ unix: Int) -> String {
        Date(timeIntervalSince1970: TimeInterval(unix)).formatted(date: .omitted, time: .shortened)
    }
}
