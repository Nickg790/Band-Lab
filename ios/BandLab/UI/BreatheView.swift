import Charts
import SwiftUI

/// Breathing coach: slow paced breathing with an expanding circle and band buzz cues, live heart rate and HRV,
/// and a before/after result.
struct BreatheView: View {
    @EnvironmentObject var link: BandLink
    @StateObject private var session = BreatheSession()
    @AppStorage("breathe.pace") private var pace = 6.0
    @AppStorage("breathe.minutes") private var minutes = 2
    @State private var visible = false
    /// Seconds into the session under the thumb while scrubbing the HRV chart.
    @State private var hrvScrubX: Double?
    /// Opened from the Live tab, which keeps live mode on itself: don't switch it off when going back there
    /// (the two screens' appear/disappear calls can arrive in either order).
    var keepLiveOnExit = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if session.running {
                    guide
                } else if let r = session.result {
                    ResultCard(result: r)
                } else {
                    setup
                }
                liveTiles
                if !session.samples.isEmpty { hrvChart }
                controls
                Text("""
                Slow breathing around 6 breaths a minute is a simple, well-studied way to calm down. \
                HRV here is a rolling estimate over roughly the last minute of beats from the band, and slow \
                breathing itself makes beat-to-beat variability swing more, so a rise during a session is expected. \
                It's a relaxation guide, not a medical measurement.
                """)
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                LiveAbout(.hrv)
            }
            .padding()
        }
        .navigationTitle("Breathe")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            visible = true
            link.setLive(true)
            // The Live tab switches live mode off as this screen is pushed over it; turn it back on.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { if visible { link.setLive(true) } }
        }
        .onDisappear {
            visible = false
            session.cancel()
            if !keepLiveOnExit { link.setLive(false) }
        }
    }

    // MARK: pieces

    private var setup: some View {
        VStack(spacing: 14) {
            Image(systemName: "wind").font(.system(size: 44)).foregroundStyle(Theme.accent).padding(.top, 8)
            Picker("Pace", selection: $pace) {
                ForEach(BreatheSession.paces, id: \.self) { p in
                    Text(String(format: p == p.rounded() ? "%.0f / min" : "%.1f / min", p)).tag(p)
                }
            }
            .pickerStyle(.segmented)
            let cycle = 60 / pace
            Text(String(format: "Breathe in %.1f s · out %.1f s", cycle * BreatheSession.inhaleShare,
                        cycle * (1 - BreatheSession.inhaleShare)))
                .font(.subheadline).foregroundStyle(.secondary)
            Stepper("Length: \(minutes) min", value: $minutes, in: 1...10)
            Text("The band gives one short buzz when it's time to breathe in and a softer double buzz to breathe out, so you can close your eyes.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .padding()
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
    }

    /// The breathing circle, driven by the clock so it stays in step with the buzzes.
    private var guide: some View {
        TimelineView(.animation) { ctx in
            let e = session.elapsed(at: ctx.date)
            let p = session.phaseInfo(at: e)
            let inhale = p.phase == .inhale
            let color = inhale ? Theme.accent : Theme.sleep
            VStack(spacing: 14) {
                ZStack {
                    Circle().stroke(Theme.line, lineWidth: 2)
                    Circle()
                        .fill(RadialGradient(colors: [color.opacity(0.9), color.opacity(0.35)], center: .center,
                                             startRadius: 0, endRadius: 130))
                        .scaleEffect(session.scale(at: e))
                    VStack(spacing: 4) {
                        Text(inhale ? "Breathe in" : "Breathe out").font(.title2.weight(.semibold))
                        let total = inhale ? session.inhaleSeconds : session.exhaleSeconds
                        Text(String(format: "%.0f", max(1, (total * (1 - p.progress)).rounded(.up))))
                            .font(.headline).monospacedDigit().foregroundStyle(.white.opacity(0.8))
                    }
                }
                .frame(width: 260, height: 260)
                let left = max(0, session.length - e)
                Text(String(format: "%d:%02d left", Int(left) / 60, Int(left) % 60))
                    .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.vertical, 8)
    }

    private var liveTiles: some View {
        HStack {
            tile("Heart rate", link.liveHR.map { "\($0) bpm" } ?? "–", HeartZones.color(hr: link.liveHR.map(Double.init)),
                 info: .heartRate)
            // Before live beat-to-beat data arrives, show the last HRV from the Live screen instead of a dash.
            tile("HRV (rolling)", hrvText, .primary, info: .hrv)
        }
    }

    private var hrvText: String {
        if let v = link.liveRMSSD { return String(format: "%.0f ms", v) }
        if let v = LiveStats.shared.hrv.latest { return String(format: "%.0f ms · last", v) }
        return "–"
    }

    private var hrvChart: some View {
        let points = session.samples.filter { $0.hrv != nil }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("HRV DURING THIS SESSION").font(.caption.weight(.bold)).tracking(1).foregroundStyle(.secondary)
                Spacer()
                MetricInfoButton(.hrv)
            }
            if points.isEmpty {
                Text("Waiting for beat-to-beat data…").font(.footnote).foregroundStyle(.secondary).frame(height: 140)
            } else {
                let picked = ChartScrub.nearest(points, to: hrvScrubX) { $0.t }
                Chart {
                    ForEach(points) { s in
                        LineMark(x: .value("Seconds", s.t), y: .value("HRV", s.hrv ?? 0))
                            .interpolationMethod(.monotone)
                            .foregroundStyle(Theme.accent)
                    }
                    if let s = picked, let hrv = s.hrv {
                        ScrubMarker(x: s.t, y: hrv, text: ChartScrub.elapsed(s.t) + String(format: " · %.0f ms", hrv))
                    }
                }
                .chartYScale(domain: .automatic(includesZero: false))
                .chartScrub($hrvScrubX)
                .chartXAxis {
                    AxisMarks { v in
                        AxisGridLine()
                        AxisValueLabel { if let s = v.as(Double.self) { Text(String(format: "%d:%02d", Int(s) / 60, Int(s) % 60)) } }
                    }
                }
                .frame(height: 140)
            }
        }
        .padding()
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder private var controls: some View {
        if session.running {
            Button(role: .destructive) { session.stop() } label: {
                Text("Stop").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered).controlSize(.large)
        } else {
            VStack(spacing: 6) {
                Button { session.start(pace: pace, minutes: minutes) } label: {
                    Text(session.result == nil ? "Start \(minutes) min" : "Again").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                if !link.dataChannel {
                    Text("Band not connected: the circle still guides you, but there are no buzzes or HRV.")
                        .font(.caption).foregroundStyle(Theme.yellow).multilineTextAlignment(.center)
                }
                if session.result != nil {
                    Button("Change pace or length") { session.reset() }.font(.subheadline)
                }
            }
        }
    }

    private func tile(_ name: String, _ value: String, _ color: Color, info: MetricInfo? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(name.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                if let info { MetricInfoButton(info).font(.caption2) }
            }
            Text(value).font(.title3.weight(.semibold)).monospacedDigit().foregroundStyle(color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
    }
}

/// Before/after: HRV and heart rate in the first vs the last 15 seconds of the session.
private struct ResultCard: View {
    let result: BreatheSession.Result

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(String(format: "SESSION DONE · %d:%02d", Int(result.seconds) / 60, Int(result.seconds) % 60))
                .font(.caption.weight(.bold)).tracking(1).foregroundStyle(.secondary)
            row("HRV", result.startHRV, result.endHRV, unit: "ms", change: result.hrvChange,
                color: (result.hrvChange ?? 0) > 0 ? Theme.green : .primary)
            row("Heart rate", result.startHR, result.endHR, unit: "bpm", change: result.hrChange, color: .primary)
            if let c = result.hrvChange {
                Text(c > 0 ? "HRV rose during the session: a sign your body relaxed."
                           : "HRV didn't rise this time. That's normal now and then; a longer session can help.")
                    .font(.subheadline)
            } else {
                Text("No beat-to-beat data from the band, so there's no HRV comparison.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Text("Start = first 15 s, end = last 15 s.").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
    }

    private func row(_ name: String, _ a: Double?, _ b: Double?, unit: String, change: Double?, color: Color) -> some View {
        let f = { (v: Double?) in v.map { String(format: "%.0f", $0) } ?? "–" }
        return HStack {
            Text(name).font(.headline)
            Spacer()
            Text("\(f(a)) → \(f(b)) \(unit)").monospacedDigit()
            Text(change.map { String(format: "%+.0f", $0) } ?? "")
                .font(.headline).monospacedDigit().foregroundStyle(color).frame(minWidth: 48, alignment: .trailing)
        }
    }
}
