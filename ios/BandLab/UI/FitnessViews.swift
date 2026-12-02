import SwiftUI

// MARK: - Strain, live

/// Today's strain as it builds, with WHOOP-style bands and a target from this morning's recovery.
struct LiveStrainPanel: View {
    @EnvironmentObject var engine: Engine
    @EnvironmentObject var tracker: DayTracker

    var body: some View {
        let day = tracker.today
        let target = StrainScale.target(recovery: engine.nights.last?.recovery)
        VStack(spacing: 16) {
            Dial(label: "Strain so far", value: day?.strain, max: 21, unit: "", color: Theme.strain, decimals: 1, big: true)
            Text(StrainScale.category(day?.strain)).font(.headline).foregroundStyle(Theme.strain)
            if let target { StrainTargetBar(strain: day?.strain ?? 0, target: target) }
            // Today is still building: show progress toward your usual full day, not a verdict on a partial day.
            UsualDayProgress(icon: "bolt.heart", name: "Strain so far", value: day?.strain,
                             usual: Baselines.daily(.strain, nights: engine.nights, whoop: engine.whoopDays),
                             unit: "", decimals: 1)
            UsualDayProgress(icon: "flame", name: "Calories so far", value: day?.calories,
                             usual: Baselines.daily(.calories, nights: engine.nights, whoop: engine.whoopDays), unit: "kcal")
            UsualDayProgress(icon: "figure.walk", name: "Steps so far", value: day?.steps.map(Double.init),
                             usual: Baselines.daily(.steps, nights: engine.nights, whoop: engine.whoopDays), unit: "")
            HStack {
                tile("Avg HR", day?.avgHR.map { String(format: "%.0f", $0) } ?? "–")
                tile("Max HR", day?.maxHR.map { String(format: "%.0f", $0) } ?? "–")
            }
            WorkoutControls()
            if let z = day?.zoneMinutes { ZoneBars(minutes: z) }
            Text(StrainScale.explanation).font(.footnote).foregroundStyle(.secondary)
            if let u = day?.updated {
                Text("Since you fell asleep last night · updated " + u.formatted(date: .omitted, time: .shortened))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func tile(_ name: String, _ value: String) -> some View {
        VStack(spacing: 4) {
            Text(value).font(.title3.weight(.bold)).monospacedDigit()
            Text(name).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
    }
}

/// 0–21 bar with the four bands, today's target range and where you are now.
struct StrainTargetBar: View {
    let strain: Double
    let target: ClosedRange<Double>

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { g in
                let w = g.size.width
                let x = { (v: Double) in CGFloat(v / 21) * w }
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.line).frame(height: 10)
                    Capsule().fill(Theme.strain.opacity(0.35))
                        .frame(width: x(target.upperBound) - x(target.lowerBound), height: 10)
                        .offset(x: x(target.lowerBound))
                    Circle().fill(Theme.strain).frame(width: 16, height: 16)
                        .offset(x: min(w - 16, max(0, x(strain) - 8)))
                }
            }
            .frame(height: 16)
            HStack {
                Text("Today's target \(Int(target.lowerBound))–\(Int(target.upperBound))").font(.subheadline.weight(.semibold))
                Spacer()
                Text(strain < target.lowerBound ? "room to push" : strain <= target.upperBound ? "on target ✓" : "above target")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
    }
}

struct ZoneBars: View {
    let minutes: [Double]
    var body: some View {
        let colors: [Color] = [.gray, .blue, .teal, Theme.green, Theme.yellow, Theme.red]
        VStack(alignment: .leading, spacing: 8) {
            Text("TIME IN HEART-RATE ZONES").font(.caption.weight(.bold)).tracking(1).foregroundStyle(.secondary)
            ForEach((1...5).reversed(), id: \.self) { i in
                HStack {
                    Text("Zone \(i)").frame(width: 56, alignment: .leading).font(.subheadline)
                    GeometryReader { g in
                        Capsule().fill(colors[i])
                            .frame(width: max(4, g.size.width * minutes[i] / max(1, minutes.dropFirst().max() ?? 1)))
                    }
                    .frame(height: 10)
                    Text(String(format: "%d:%02d", Int(minutes[i]) / 60, Int(minutes[i]) % 60))
                        .font(.subheadline).monospacedDigit().foregroundStyle(.secondary).frame(width: 48, alignment: .trailing)
                }
            }
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
    }
}

// MARK: - VO2 max

struct VO2Detail: View {
    @EnvironmentObject var engine: Engine
    @State private var anchorText = ""
    @State private var profile = Profile.current

    var body: some View {
        let est = Fitness.vo2(engine.nights)
        List {
            Section {
                VStack(spacing: 6) {
                    Text(est.map { String(format: "%.0f", $0.value) } ?? "–")
                        .font(.system(size: 72, weight: .bold, design: .rounded)).monospacedDigit()
                    Text("mL/kg/min").foregroundStyle(.secondary)
                    if let est {
                        Text(est.category).font(.headline).foregroundStyle(Theme.accent)
                        Text(est.calibrated ? "Calibrated estimate" : "Not calibrated yet: enter a known value below")
                            .font(.caption).foregroundStyle(est.calibrated ? Color.secondary : Theme.yellow)
                    } else {
                        Text("Needs at least 2 nights of data").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }
            Section {
                NavigationLink { FitnessAgeView() } label: { FitnessAgeRow() }
            }
            Section("What it is") {
                Text(Fitness.explanation).font(.subheadline)
            }
            Section {
                HStack {
                    TextField("e.g. 46", text: $anchorText).keyboardType(.decimalPad)
                    Button("Calibrate") {
                        guard let v = Double(anchorText.replacingOccurrences(of: ",", with: ".")), let e = est else { return }
                        profile.vo2Anchor = v
                        profile.vo2Offset = v - e.raw
                        Profile.current = profile
                        anchorText = ""
                    }
                    .disabled(est == nil)
                }
                if let a = profile.vo2Anchor { Text("Calibrated to \(String(format: "%.0f", a))").font(.caption) }
            } header: { Text("Calibrate") } footer: {
                Text("Enter your last VO₂ max from WHOOP (or a lab test). From then on Band Lab tracks how it changes.")
            }
        }
        .navigationTitle("VO₂ max")
    }
}
