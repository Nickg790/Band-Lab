import Foundation

/// Intimacy session: press Start, put the phone away. Heart rate from the band's live stream (which keeps arriving
/// while the app is in the background) is recorded, and the session ends ON ITS OWN when your heart rate has
/// clearly risen and then settled back down. No rating: only what the heart rate shows.
///
/// Auto-end rule:
///  - "rest" = last night's resting heart rate (60 when there is no night yet).
///  - The session must last at least 3 min and the 10-second average heart rate must reach rest + 20 bpm.
///  - After the peak, once heart rate stays below "calm" = max(rest + 12, rest + 25 % of the rise) for 3 minutes,
///    the session ends at the START of that calm stretch.
///  - It also ends after 90 minutes, after 20 minutes with no rise (not saved), or when the band has sent nothing
///    for 10 minutes (ends at the last reading).
/// The peak moment (highest 10-second average) is shown as the estimated climax. Everything is kept on this phone only.
final class SexSession: ObservableObject {
    static let shared = SexSession()

    struct Record: Codable, Identifiable, Equatable {
        var id = UUID()
        var start: Date
        var end: Date
        var peakAt: Date
        var rest: Double
        var avgHR: Double
        var peakHR: Double
        var kcal: Double
        var strain: Double
        var zoneSeconds: [Double]        // zones 0-5
        var endedBy: String              // "auto", "manual", "limit", "signal"
        var curve: [Double]              // 15-second averages for the chart

        var minutes: Double { end.timeIntervalSince(start) / 60 }
        var minutesToPeak: Double { peakAt.timeIntervalSince(start) / 60 }
    }

    @Published private(set) var running = false
    @Published private(set) var startDate: Date?
    @Published private(set) var currentHR: Int?
    @Published private(set) var peakSoFar: Double?
    @Published private(set) var stage = ""                 // short status line for the screen
    @Published private(set) var last: Record?
    @Published private(set) var history: [Record] = SexSession.loadHistory()
    @Published private(set) var note = ""                  // why the last session ended without a result

    private let q = DispatchQueue(label: "sexsession")
    private var samples: [(t: Double, hr: Double)] = []   // seconds since start, bpm
    private var start = Date()
    private var rest = 60.0
    private var maxHR = 190.0
    private var lastEval = 0.0
    private var lastSaved = 0.0
    private var active = false

    static let minSeconds = 180.0
    static let calmSeconds = 180.0
    static let riseNeeded = 20.0
    static let limitSeconds = 90.0 * 60
    static let noRiseSeconds = 20.0 * 60
    static let silenceSeconds = 10.0 * 60

    private init() { restore() }

    // MARK: control (main thread)

    func begin() {
        let nights = Engine.shared.nights
        let r = HeartZones.range(nights)
        let restHR = nights.last?.rhr ?? 60
        let now = Date()
        q.sync {
            samples = []; start = now; rest = restHR; maxHR = r.max; lastEval = 0; lastSaved = 0; active = true
        }
        running = true; startDate = now; peakSoFar = nil; currentHR = nil; note = ""
        stage = "Recording. Put the phone away, it ends by itself."
        persistActive()
    }

    /// Ends now (the Stop button). Saved if heart rate rose enough to measure anything.
    func stopNow() {
        q.async { self.finish(endT: self.samples.last?.t ?? Date().timeIntervalSince(self.start), how: "manual") }
    }

    func cancel() {
        q.sync { active = false; samples = [] }
        running = false; startDate = nil; stage = ""
        UserDefaults.standard.removeObject(forKey: Self.activeKey)
    }

    func delete(_ r: Record) {
        history.removeAll { $0.id == r.id }
        if last?.id == r.id { last = nil }
        Self.saveHistory(history)
    }

    // MARK: heart rate (BLE queue)

    func onHR(_ hr: Int) {
        guard hr > 30 else { return }
        q.async {
            guard self.active else { return }
            let t = Date().timeIntervalSince(self.start)
            if let lt = self.samples.last?.t, t - lt > Self.silenceSeconds {
                self.finish(endT: lt, how: "signal"); return
            }
            self.samples.append((t: t, hr: Double(hr)))
            if t - self.lastEval >= 5 { self.lastEval = t; self.evaluate(t) }
            if t - self.lastSaved >= 60 { self.lastSaved = t; self.persistSamples() }
            DispatchQueue.main.async { self.currentHR = hr }
        }
    }

    /// Called by the screen's timer too, so a lost band still ends the session.
    func tick() {
        q.async {
            guard self.active else { return }
            let t = Date().timeIntervalSince(self.start)
            if let lt = self.samples.last?.t, t - lt > Self.silenceSeconds { self.finish(endT: lt, how: "signal") }
            else if self.samples.isEmpty, t > Self.silenceSeconds { self.finish(endT: t, how: "signal") }
            else if t >= Self.limitSeconds { self.finish(endT: t, how: "limit") }
        }
    }

    // MARK: rules (on q)

    /// 10-second rolling averages: (time at the middle, bpm).
    private func smooth(_ s: [(t: Double, hr: Double)]) -> [(t: Double, hr: Double)] {
        var out: [(t: Double, hr: Double)] = []
        var j = 0, sum = 0.0
        for i in s.indices {
            sum += s[i].hr
            while s[i].t - s[j].t > 10 { sum -= s[j].hr; j += 1 }
            let n = Double(i - j + 1)
            if s[i].t - s[j].t >= 5 || i == s.count - 1 { out.append((t: (s[i].t + s[j].t) / 2, hr: sum / n)) }
        }
        return out
    }

    private func evaluate(_ t: Double) {
        let sm = smooth(samples)
        guard let peak = sm.max(by: { $0.hr < $1.hr }) else { return }
        DispatchQueue.main.async { self.peakSoFar = peak.hr }
        let rise = peak.hr - rest
        if t >= Self.limitSeconds { finish(endT: t, how: "limit"); return }
        if rise < Self.riseNeeded {
            if t >= Self.noRiseSeconds { finish(endT: t, how: "norise") }
            else { setStage("Recording · waiting for heart rate to rise") }
            return
        }
        let calm = max(rest + 12, rest + 0.25 * rise)
        // Start of the current stretch below `calm` after the peak.
        var calmStart: Double? = nil
        for p in sm.reversed() {
            if p.t <= peak.t || p.hr >= calm { break }
            calmStart = p.t
        }
        if let c = calmStart, t >= Self.minSeconds, t - c >= Self.calmSeconds {
            finish(endT: c, how: "auto")
        } else if calmStart != nil {
            setStage("Heart rate settling · ends after 3 calm minutes")
        } else {
            setStage("Recording · heart rate up")
        }
    }

    private func setStage(_ s: String) { DispatchQueue.main.async { if self.stage != s { self.stage = s } } }

    private func finish(endT: Double, how: String) {
        guard active else { return }
        active = false
        let s = samples.filter { $0.t <= endT + 1 }
        let sm = smooth(s)
        let startDate = start
        UserDefaults.standard.removeObject(forKey: Self.activeKey)
        guard let peak = sm.max(by: { $0.hr < $1.hr }), peak.hr - rest >= 10, endT >= 60 else {
            let why = how == "norise" ? "Ended after 20 minutes: heart rate never rose, nothing saved."
                : how == "signal" ? "Ended: the band stopped sending heart rate, not enough to save."
                : "Ended: not enough heart-rate change to measure, nothing saved."
            DispatchQueue.main.async {
                self.running = false; self.startDate = nil; self.stage = ""; self.note = why
            }
            if how != "manual" { Notifier.post(id: "sexsession", title: "Session ended", body: why) }
            return
        }
        // Per-second series (samples come ~1/s; weight each by the gap to the next, capped at 5 s).
        var secs = 0.0, hrSum = 0.0, kcal = 0.0
        var zones = [Double](repeating: 0, count: 6)
        let p = Profile.current
        let reserve = max(20, maxHR - rest)
        var minuteBins: [Int: (Double, Double)] = [:]
        for (i, x) in s.enumerated() {
            let dt = i + 1 < s.count ? min(5, max(0, s[i + 1].t - x.t)) : 1
            secs += dt; hrSum += x.hr * dt
            // Keytel et al. 2005 energy from heart rate (kJ/min → kcal/min), never below resting energy.
            let male: Double = -55.0969 + 0.6309 * x.hr + 0.1988 * p.weightKg + 0.2017 * p.age
            let female: Double = -20.4022 + 0.4472 * x.hr - 0.1263 * p.weightKg + 0.074 * p.age
            let kj = p.isMale ? male : female
            kcal += max(p.bmr / 1440, kj / 4.184) * dt / 60
            let pct = (x.hr - rest) / reserve * 100
            zones[HeartZones.cutoffs.filter { pct >= $0 }.count] += dt
            let m = Int(x.t / 60); let b = minuteBins[m] ?? (0, 0); minuteBins[m] = (b.0 + x.hr, b.1 + 1)
        }
        // Strain of the session alone, with the day-strain formula (load from minutes averaging >= 94 bpm).
        let load = minuteBins.values.map { $0.0 / $0.1 }.filter { $0 >= 94 }.reduce(0) { $0 + exp(0.065 * ($1 - 100)) }
        let strain = load > 0 ? min(21, 0.78115 * pow(load, 0.40855)) : 0
        var curve: [Double] = []
        var k = 0.0
        while k <= endT {
            let w = s.filter { $0.t >= k && $0.t < k + 15 }.map(\.hr)
            curve.append(w.isEmpty ? (curve.last ?? rest) : w.reduce(0, +) / Double(w.count))
            k += 15
        }
        let rec = Record(start: startDate, end: startDate.addingTimeInterval(endT),
                         peakAt: startDate.addingTimeInterval(peak.t), rest: rest,
                         avgHR: secs > 0 ? hrSum / secs : peak.hr, peakHR: peak.hr, kcal: kcal, strain: strain,
                         zoneSeconds: zones, endedBy: how == "norise" ? "auto" : how, curve: curve)
        DispatchQueue.main.async {
            self.history.append(rec)
            Self.saveHistory(self.history)
            self.last = rec
            self.running = false; self.startDate = nil; self.stage = ""
        }
        Notifier.post(id: "sexsession", title: "Session done · \(Self.clock(rec.minutes))",
                      body: String(format: "Peak %.0f bpm at %@ in. Average %.0f bpm, %.0f kcal. Tap to see the stats.",
                                   rec.peakHR, Self.clock(rec.minutesToPeak), rec.avgHR, rec.kcal))
    }

    // MARK: summaries

    /// Previous sessions (not this one) for "vs your usual".
    func usual(excluding r: Record) -> (minutes: Double, toPeak: Double, peak: Double, kcal: Double)? {
        let o = history.filter { $0.id != r.id }
        guard o.count >= 2 else { return nil }
        func med(_ v: [Double]) -> Double { let s = v.sorted(); return s[s.count / 2] }
        return (med(o.map(\.minutes)), med(o.map(\.minutesToPeak)), med(o.map(\.peakHR)), med(o.map(\.kcal)))
    }

    /// Days (yyyy-MM-dd, local) with a recorded session, for the check-in's "yesterday" answer.
    func hadSession(on day: String) -> Bool {
        history.contains { Self.dayString($0.start) == day }
    }

    static func dayString(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: d)
    }

    static func clock(_ minutes: Double) -> String {
        let s = Int((minutes * 60).rounded())
        return s >= 3600 ? String(format: "%d h %02d min", s / 3600, (s % 3600) / 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    // MARK: storage (UserDefaults, this phone only)

    private static let historyKey = "sexSessions"
    private static let activeKey = "sexSessionActive"

    private static func loadHistory() -> [Record] {
        guard let d = UserDefaults.standard.data(forKey: historyKey) else { return [] }
        return (try? JSONDecoder().decode([Record].self, from: d)) ?? []
    }

    private static func saveHistory(_ h: [Record]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(h), forKey: historyKey)
    }

    private struct Active: Codable { var start: Date; var rest: Double; var maxHR: Double; var t: [Double]; var hr: [Double] }

    private func persistActive() { q.async { self.persistSamples() } }

    private func persistSamples() {
        let a = Active(start: start, rest: rest, maxHR: maxHR, t: samples.map(\.t), hr: samples.map(\.hr))
        UserDefaults.standard.set(try? JSONEncoder().encode(a), forKey: Self.activeKey)
    }

    /// If iOS relaunched the app in the middle of a session, carry on with what was saved.
    private func restore() {
        guard let d = UserDefaults.standard.data(forKey: Self.activeKey),
              let a = try? JSONDecoder().decode(Active.self, from: d) else { return }
        guard Date().timeIntervalSince(a.start) < Self.limitSeconds + 600 else {
            UserDefaults.standard.removeObject(forKey: Self.activeKey); return
        }
        start = a.start; rest = a.rest; maxHR = a.maxHR
        samples = zip(a.t, a.hr).map { (t: $0, hr: $1) }
        lastEval = a.t.last ?? 0; lastSaved = lastEval; active = true
        running = true; startDate = a.start; stage = "Recording"
    }
}
