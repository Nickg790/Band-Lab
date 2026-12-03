import SwiftUI

/// Extra cards on Today under the coaching line (sleep stages, workouts, illness, SpO2 dips). Owned by the insights helper.
/// Each card only appears when it has something to say.
struct InsightsStack: View {
    let night: Night
    @EnvironmentObject var engine: Engine
    @EnvironmentObject var tracker: DayTracker

    private var prior: [Night] { Array(engine.nights.filter { $0.onset < night.onset }.suffix(30)) }
    private var isLatest: Bool { engine.nights.last?.onset == night.onset }

    /// Today's live workouts when looking at the latest night, else the ones stored with that day.
    private var workouts: [Workout] {
        if isLatest, let today = tracker.today { return today.workouts }
        return night.workouts ?? []
    }

    private var illnessSigns: Int? {
        night.illnessSigns ?? Illness.check(night, prior: prior)?.signs
    }

    private var restorativeUsual: Double? {
        let v = prior.compactMap(\.restorativePct)
        return v.isEmpty ? nil : v.reduce(0, +) / Double(v.count)
    }

    var body: some View {
        Group {
            if let signs = illnessSigns, signs >= 2 {
                NavigationLink { RecoveryDetail(night: night, prior: prior) } label: { illnessCard(signs) }
                    .buttonStyle(.plain)
            }
            if let r = night.restorativePct {
                NavigationLink { SleepDetail(night: night, prior: prior) } label: {
                    MetricCard(icon: "moon.stars", name: "Restorative sleep %", value: r, unit: "%",
                               base: restorativeUsual, higherIsBetter: true, note: "deep + REM · estimate")
                }
                .buttonStyle(.plain)
            }
            if let irr = night.irregularMin, irr >= 1 {
                NavigationLink { SleepDetail(night: night, prior: prior) } label: { rhythmLine(irr) }
                    .buttonStyle(.plain)
            }
            if let dips = night.spo2Dips, dips > 0 {
                NavigationLink { SleepDetail(night: night, prior: prior) } label: { dipsLine(dips) }
                    .buttonStyle(.plain)
            }
            if !workouts.isEmpty {
                NavigationLink { StrainDetail(night: night, prior: prior) } label: { activitiesCard }
                    .buttonStyle(.plain)
            }
            if isLatest {
                NavigationLink { BodyClockDetail() } label: { BodyClockCard() }
                    .buttonStyle(.plain)
            }
        }
        // body clock: analyse on first show and again whenever a night is added or rescored (cached per night)
        .onAppear { if BodyClock.shared.result == nil { BodyClock.shared.refresh(nights: engine.nights) } }
        .onChange(of: engine.nights.last?.wake) { BodyClock.shared.refresh(nights: engine.nights) }
    }

    private func illnessCard(_ signs: Int) -> some View {
        let color = signs >= 3 ? Theme.red : Theme.yellow
        return VStack(alignment: .leading, spacing: 6) {
            Label(Illness.title(signs), systemImage: "exclamationmark.triangle.fill")
                .font(.headline.weight(.heavy)).foregroundStyle(color)
            Text(Illness.advice(signs)).font(.subheadline).foregroundStyle(.secondary)
        }
        .cardStyle(tint: color)
    }

    private func rhythmLine(_ minutes: Double) -> some View {
        let nights = engine.nights.suffix(7).filter { ($0.irregularMin ?? 0) >= 1 }.count
        return HStack(spacing: 10) {
            iconBadge("waveform.path.ecg", Theme.yellow)
            Text(String(format: "%.0f min of irregular heart rhythm while asleep", minutes))
            Text(nights > 1 ? "· \(nights) of last 7 nights" : "· heads-up").foregroundStyle(.secondary)
            Spacer()
            Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.secondary)
        }
        .font(.subheadline)
        .cardStyle(padding: 12)
    }

    private func dipsLine(_ dips: Int) -> some View {
        HStack(spacing: 10) {
            iconBadge("drop.fill", Theme.yellow)
            Text("\(dips) blood-oxygen dip\(dips == 1 ? "" : "s") overnight")
            Text("· informational").foregroundStyle(.secondary)
            Spacer()
            Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.secondary)
        }
        .font(.subheadline)
        .cardStyle(padding: 12)
    }

    /// Small tinted circle behind a symbol, matching the other rows on Today.
    private func iconBadge(_ name: String, _ color: Color) -> some View {
        Image(systemName: name).font(.subheadline.weight(.semibold)).foregroundStyle(color)
            .frame(width: 34, height: 34)
            .background(color.opacity(0.15), in: Circle())
    }

    private var activitiesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(isLatest ? "ACTIVITIES TODAY" : "ACTIVITIES").font(.caption.weight(.heavy)).tracking(1.2)
                    .foregroundStyle(Theme.secondaryText)
                Spacer()
                Text("detected automatically").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(workouts) { WorkoutRow(workout: $0) }
        }
        .cardStyle()
    }
}
