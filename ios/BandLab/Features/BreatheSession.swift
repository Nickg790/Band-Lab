import Foundation
import UIKit

/// Paced breathing with band haptic cues.
///
/// One breath = inhale 40 % + exhale 60 % of 60 / pace seconds (6 breaths/min: in 4 s, out 6 s). The phase is always
/// computed from the wall clock since the start, so the circle, the words and the buzzes stay in step even if a
/// timer callback is late. Cues: a single short buzz when an inhale starts, a softer double buzz when an exhale starts.
/// Heart rate and HRV come from the live stream (`BandLink.liveHR` / `liveRMSSD`, a rolling RMSSD over the last
/// ~60 beats, so roughly the last minute).
final class BreatheSession: ObservableObject {
    enum Phase { case inhale, exhale }

    struct Sample: Identifiable {
        let id = UUID()
        let t: Double          // seconds since the start
        let hr: Double?
        let hrv: Double?
    }

    struct Result {
        let seconds: Double
        let startHRV: Double?
        let endHRV: Double?
        let startHR: Double?
        let endHR: Double?
        var hrvChange: Double? { endHRV.flatMap { e in startHRV.map { e - $0 } } }
        var hrChange: Double? { endHR.flatMap { e in startHR.map { e - $0 } } }
    }

    static let paces: [Double] = [5.5, 6, 7]
    static let inhaleShare = 0.4

    // Cues (only buzz effects 47–50 and pauses).
    static let inhaleCue: [UInt8] = [48]                                         // single short buzz, 80 %
    static let exhaleCue: [UInt8] = [50, BandAlerts.pause(150), 50]               // softer double buzz, 40 %
    static let doneCue: [UInt8] = [48, BandAlerts.pause(300), 48, BandAlerts.pause(300), 48]

    @Published private(set) var running = false
    @Published private(set) var startDate: Date?
    @Published private(set) var phase: Phase = .inhale
    @Published private(set) var samples: [Sample] = []
    @Published private(set) var result: Result?

    private(set) var pace = 6.0
    private(set) var length: TimeInterval = 120
    private var timer: Timer?
    private var lastCue = -1           // index of the last cued half-breath (2 × breath + 0 inhale / 1 exhale)
    private var lastSecond = -1

    var cycle: Double { 60 / pace }
    var inhaleSeconds: Double { cycle * Self.inhaleShare }
    var exhaleSeconds: Double { cycle - inhaleSeconds }

    // MARK: control

    func start(pace: Double, minutes: Int) {
        stopTimer()
        self.pace = pace
        length = TimeInterval(max(1, min(10, minutes)) * 60)
        samples = []
        result = nil
        lastCue = -1
        lastSecond = -1
        startDate = Date()
        running = true
        BandLink.shared.setLive(true)
        UIApplication.shared.isIdleTimerDisabled = true      // keep the screen on: the circle is the guide
        // 20 Hz on the common run-loop mode so scrolling doesn't pause it; the phase comes from the clock anyway.
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in self?.step() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        step()
    }

    /// Ends early (Stop button). Keeps a result if at least 30 s were done.
    func stop() {
        guard running, let s = startDate else { return }
        let elapsed = Date().timeIntervalSince(s)
        stopTimer()
        BandLink.shared.stopBuzz()
        running = false
        result = elapsed >= 30 ? makeResult(seconds: elapsed) : nil
    }

    /// Leaving the screen: stop everything, including any vibration in progress.
    func cancel() {
        if running { stop() }
        stopTimer()
        BandLink.shared.stopBuzz()
    }

    func reset() { result = nil; samples = []; startDate = nil }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    // MARK: clock

    /// Phase and progress (0–1 within the phase) at `elapsed` seconds.
    func phaseInfo(at elapsed: Double) -> (phase: Phase, progress: Double) {
        let inCycle = elapsed.truncatingRemainder(dividingBy: cycle)
        if inCycle < inhaleSeconds { return (.inhale, inCycle / inhaleSeconds) }
        return (.exhale, (inCycle - inhaleSeconds) / exhaleSeconds)
    }

    /// Circle size 0.4–1: grows smoothly while breathing in, shrinks while breathing out.
    func scale(at elapsed: Double) -> Double {
        let p = phaseInfo(at: elapsed)
        let eased = (1 - cos(.pi * p.progress)) / 2                // ease in-out
        return p.phase == .inhale ? 0.4 + 0.6 * eased : 1 - 0.6 * eased
    }

    func elapsed(at date: Date) -> Double { startDate.map { max(0, date.timeIntervalSince($0)) } ?? 0 }

    private func step() {
        guard running, let s = startDate else { return }
        let e = Date().timeIntervalSince(s)
        if e >= length { finish(); return }

        let p = phaseInfo(at: e)
        let cue = Int(e / cycle) * 2 + (p.phase == .inhale ? 0 : 1)
        if cue != lastCue {
            lastCue = cue
            phase = p.phase
            BandLink.shared.buzz(effects: p.phase == .inhale ? Self.inhaleCue : Self.exhaleCue)
        }

        let second = Int(e)
        if second != lastSecond {
            lastSecond = second
            let link = BandLink.shared
            samples.append(Sample(t: e, hr: link.liveHR.map(Double.init), hrv: link.liveRMSSD))
            // Re-assert live mode now and then: the screen we came from may switch it off as this one opens.
            if second % 15 == 1 { link.setLive(true) }
        }
    }

    private func finish() {
        stopTimer()
        running = false
        BandLink.shared.buzz(effects: Self.doneCue)
        result = makeResult(seconds: length)
    }

    /// Start = mean of the first 15 s, end = mean of the last 15 s.
    private func makeResult(seconds: Double) -> Result {
        func mean(_ v: [Double]) -> Double? { v.isEmpty ? nil : v.reduce(0, +) / Double(v.count) }
        let first = samples.filter { $0.t <= 15 }
        let last = samples.filter { $0.t >= seconds - 15 }
        return Result(seconds: seconds,
                      startHRV: mean(first.compactMap(\.hrv)), endHRV: mean(last.compactMap(\.hrv)),
                      startHR: mean(first.compactMap(\.hr)), endHR: mean(last.compactMap(\.hr)))
    }
}
