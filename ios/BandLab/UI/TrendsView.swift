import Charts
import SwiftUI

struct TrendsView: View {
    @EnvironmentObject var engine: Engine
    @State private var range = 30

    struct Point: Identifiable {
        let id = UUID()
        let date: Date
        let value: Double
        let source: String
    }

    private static let dayFormat: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f
    }()

    private func points(_ band: KeyPath<Night, Double?>, _ whoop: KeyPath<WhoopDay, Double?>) -> [Point] {
        let start = Calendar.current.date(byAdding: .day, value: -range, to: Date())!
        let b = engine.nights.compactMap { n in n[keyPath: band].map { Point(date: n.date, value: $0, source: "Band") } }
        let bandDays = Set(b.map { Self.dayFormat.string(from: $0.date) })
        let w = engine.whoopDays.compactMap { d -> Point? in
            guard !bandDays.contains(d.day), let v = d[keyPath: whoop], let date = Self.dayFormat.date(from: d.day)
            else { return nil }
            return Point(date: date, value: v, source: "WHOOP history")
        }
        return (w + b).filter { $0.date >= start }.sorted { $0.date < $1.date }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    Picker("Range", selection: $range) {
                        Text("30 days").tag(30); Text("90 days").tag(90); Text("1 year").tag(365); Text("All").tag(3650)
                    }
                    .pickerStyle(.segmented)
                    chart("Recovery", "%", points(\.recovery, \.recovery))
                    chart("HRV", "ms", points(\.hrv, \.hrv))
                    chart("Resting heart rate", "bpm", points(\.rhr, \.rhr))
                    chart("Sleep performance", "%", points(\.sleepPerformanceOpt, \.sleepPerformance))
                    chart("Day strain", "", points(\.dayStrain, \.strain))
                }
                .padding()
            }
            .navigationTitle("Trends")
        }
    }

    @ViewBuilder
    private func chart(_ title: String, _ unit: String, _ pts: [Point]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                if let last = pts.last { Text(String(format: "%.0f %@", last.value, unit)).foregroundStyle(.secondary) }
            }
            if pts.isEmpty {
                Text("No data in this range").font(.footnote).foregroundStyle(.secondary).frame(height: 120)
            } else {
                Chart(pts) { p in
                    LineMark(x: .value("Date", p.date), y: .value(title, p.value))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(by: .value("Source", p.source))
                }
                .chartForegroundStyleScale(["WHOOP history": Color.gray, "Band": Theme.accent])
                .chartYScale(domain: .automatic(includesZero: false))
                .frame(height: 150)
            }
        }
        .padding()
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
    }
}

private extension Night {
    var sleepPerformanceOpt: Double? { sleepPerformance > 0 ? sleepPerformance : nil }
}
