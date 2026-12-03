import SwiftUI

/// Top-of-Today warnings: app expiry (sideloaded install running out) and bedtime readiness problems while
/// they apply (from 2 h before the bedtime check until the alarm). Shows nothing when all is well.
struct AlertsStack: View {
    @ObservedObject private var link = BandLink.shared
    // Observed so the stack updates as soon as the bedtime-check settings change.
    @AppStorage(BedtimeCheck.enabledKey) private var bedtimeOn = true
    @AppStorage(BedtimeCheck.minuteKey) private var bedtimeMinute = BedtimeCheck.defaultMinute

    private struct Item: Identifiable {
        let id: String
        let icon: String
        let title: String
        let detail: String
        let color: Color
    }

    private func items(now: Date) -> [Item] {
        var out: [Item] = []
        if let e = AppExpiry.banner(now: now) {
            out.append(Item(id: "expiry", icon: "hourglass", title: e.title, detail: e.detail,
                            color: e.lastDay ? Theme.red : Theme.yellow))
        }
        if bedtimeOn, AlarmConfig.current.enabled, BedtimeCheck.shared.inBedtimeWindow(now) {
            for p in BedtimeCheck.problems(link: link) {
                out.append(Item(id: "bedtime." + p.id, icon: p.id == "battery" ? "battery.25" : "exclamationmark.triangle.fill",
                                title: p.title, detail: p.fix, color: p.severe ? Theme.red : Theme.yellow))
            }
        }
        return out
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { ctx in
            let list = items(now: ctx.date)
            if !list.isEmpty {
                VStack(spacing: 8) {
                    ForEach(list) { card($0) }
                }
            }
        }
    }

    private func card(_ i: Item) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: i.icon).font(.subheadline.weight(.bold)).foregroundStyle(i.color)
                .frame(width: 34, height: 34)
                .background(i.color.opacity(0.16), in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(i.title).font(.subheadline.weight(.bold)).fixedSize(horizontal: false, vertical: true)
                Text(i.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .cardStyle(padding: 12, tint: i.color)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}
