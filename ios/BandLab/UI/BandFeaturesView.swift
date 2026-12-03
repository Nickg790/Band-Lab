import SwiftUI

/// More › "Breathing, alerts & timer": the breathing coach, a countdown timer and the band buzz alerts.
struct BandFeaturesView: View {
    @EnvironmentObject var link: BandLink
    @ObservedObject private var alerts = BandAlerts.shared

    // Same keys BandAlerts reads (all off by default).
    @AppStorage(BandAlerts.Key.stressOn) private var stressOn = false
    @AppStorage(BandAlerts.Key.stressMinutes) private var stressMinutes = 10
    @AppStorage(BandAlerts.Key.zoneOn) private var zoneOn = false
    @AppStorage(BandAlerts.Key.zoneTarget) private var zoneTarget = 2
    @AppStorage(BandAlerts.Key.bedtimeOn) private var bedtimeOn = false
    @AppStorage(BandAlerts.Key.bedtimeEarly) private var bedtimeEarly = 0

    var body: some View {
        Form {
            Section {
                NavigationLink { BreatheView() } label: {
                    Label("Breathing coach", systemImage: "wind")
                }
                HStack {
                    Text("What slow breathing does to HRV").font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                    MetricInfoButton(.hrv)
                }
            } footer: {
                Text("Paced breathing (5.5–7 breaths a minute) with buzz cues on the band and your live heart rate and HRV.")
            }

            Section("Timer") { TimerCard() }

            Section {
                HStack {
                    Toggle("High stress", isOn: $stressOn)
                    MetricInfoButton(.stress)
                }
                if stressOn {
                    Stepper("After \(stressMinutes) min of high stress", value: $stressMinutes, in: 5...30, step: 5)
                    if !alerts.stressNote.isEmpty {
                        Text(alerts.stressNote).font(.caption).foregroundStyle(.secondary)
                    }
                }
            } header: { Text("Band buzz alerts") } footer: {
                Text("""
                Three soft taps and a notification when your stress score has stayed high (67+) for \(stressMinutes) \
                minutes while you were still, at most once an hour. Exercise doesn't count. Band data reaches the \
                phone in syncs, so the alert can come a few minutes late; while this is on, the app asks the band \
                for data every 5 minutes, which uses a little more battery.
                """)
            }

            Section {
                HStack {
                    Toggle("Workout zone guard", isOn: $zoneOn)
                    MetricInfoButton(.heartZones)
                }
                if zoneOn {
                    Picker("Target zone", selection: $zoneTarget) {
                        ForEach(1...5, id: \.self) { z in
                            let r = HeartZones.bpmRange(z)
                            Text("Zone \(z) · \(r.lowerBound)–\(r.upperBound) bpm").tag(z)
                        }
                    }
                    zoneNow
                }
            } footer: {
                Text("While on, the band buzzes once when your heart rate has been below the target zone for 20 seconds and twice when it's above, at most once a minute. Zones are % of your heart-rate reserve (resting to max).")
            }

            Section {
                Toggle("Bedtime reminder", isOn: $bedtimeOn)
                if bedtimeOn {
                    Stepper(bedtimeEarly == 0 ? "At bedtime" : "\(bedtimeEarly) min early",
                            value: $bedtimeEarly, in: 0...60, step: 5)
                    if let t = alerts.nextBedtime {
                        LabeledContent("Next reminder", value: t.formatted(.dateTime.weekday(.abbreviated).hour().minute()))
                    } else {
                        Text("Needs at least one night of data.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("A buzz and a notification at your recommended bedtime: last night's sleep need, plus time to fall asleep, before your next band alarm (or your usual wake time if no alarm is set).")
            }

            Section {
                EmptyView()
            } footer: {
                Text("Band buzzes need the band connected and Band Lab running in the background. Notifications appear even when the band is out of range.")
            }
        }
        .screenBackground()
        .navigationTitle("Breathing, alerts & timer")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: stressOn) { _, _ in alerts.settingsChanged() }
        .onChange(of: stressMinutes) { _, _ in alerts.settingsChanged() }
        .onChange(of: zoneOn) { _, _ in alerts.settingsChanged() }
        .onChange(of: bedtimeOn) { _, _ in alerts.settingsChanged() }
        .onChange(of: bedtimeEarly) { _, _ in alerts.settingsChanged() }
        .onAppear { alerts.settingsChanged() }
    }

    /// Current heart rate and zone, colored by zone and also said in words.
    private var zoneNow: some View {
        let hr = link.liveHR.map(Double.init)
        let z = HeartZones.zone(hr)
        let where_ = hr == nil ? "no live heart rate" : z < zoneTarget ? "below target" : z > zoneTarget ? "above target" : "in target"
        return HStack {
            Circle().fill(HeartZones.color(hr: hr)).frame(width: 10, height: 10)
            Text(link.liveHR.map { "Now \($0) bpm · zone \(z)" } ?? "Now –").monospacedDigit()
            Spacer()
            Text(where_).foregroundStyle(.secondary)
        }
        .font(.subheadline)
    }
}

/// Countdown timer: presets or a custom length. The band buzzes (1 s alert × 3) when it ends; a notification is
/// scheduled for the same moment so it also works with the screen off or the band out of range.
private struct TimerCard: View {
    @ObservedObject private var alerts = BandAlerts.shared
    @AppStorage("alerts.timer.custom") private var custom = 15
    @State private var now = Date()
    private let clock = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 14) {
            if let end = alerts.timerEnd {
                let left = max(0, end.timeIntervalSince(now))
                let total = Double(max(1, alerts.timerLength))
                ZStack {
                    Circle().stroke(Theme.line, lineWidth: 8)
                    Circle().trim(from: 0, to: CGFloat(left / total))
                        .stroke(Theme.accent, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    VStack(spacing: 2) {
                        Text(clockText(left)).font(.system(size: 40, weight: .bold, design: .rounded)).monospacedDigit()
                        Text("ends " + end.formatted(date: .omitted, time: .shortened))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 170, height: 170)
                .frame(maxWidth: .infinity)
                Button("Cancel timer", role: .destructive) { alerts.cancelTimer() }
            } else {
                if let done = alerts.timerFinished, now.timeIntervalSince(done) < 120 {
                    Label("Time's up", systemImage: "bell.fill").font(.headline).foregroundStyle(Theme.green)
                }
                HStack(spacing: 8) {
                    ForEach([1, 5, 10, 25], id: \.self) { m in
                        Button("\(m) min") { alerts.startTimer(seconds: m * 60) }
                            .buttonStyle(.bordered).frame(maxWidth: .infinity)
                    }
                }
                HStack {
                    Stepper("\(custom) min", value: $custom, in: 1...180)
                    Button("Start") { alerts.startTimer(seconds: custom * 60) }.buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(.vertical, 6)
        .onReceive(clock) { t in
            now = t
            alerts.checkTimer()
        }
    }

    private func clockText(_ s: Double) -> String {
        let t = Int(s.rounded(.up))
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60)
                         : String(format: "%d:%02d", t / 60, t % 60)
    }
}
