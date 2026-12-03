import Charts
import SwiftUI
import Whoop5Protocol

/// The last hour of band data, refreshed every 30 s while the Live screen is open (the band is synced every minute
/// meanwhile, so skin temperature, breathing and motion are at most ~1–2 minutes old).
///
/// One shared instance that outlives the Live screen, so nothing is ever blank when you come back to it:
/// - the last computed values are kept in memory and saved to UserDefaults, and shown immediately on open
///   (even right after a cold start), while a fresh computation runs in the background;
/// - every tab is computed together in one pass, so switching tabs never waits for anything;
/// - a metric that comes back empty from a refresh (e.g. breathing, which needs ~60 s of beat-to-beat data) keeps
///   its last known values, and the screen says when that reading was taken.
final class LiveStats: ObservableObject {
    struct Point: Identifiable, Codable {
        let id = UUID()
        let date: Date
        let value: Double
        enum CodingKeys: String, CodingKey { case date, value }
    }
    struct Metric: Codable {
        var points: [Point] = []
        var latest: Double? { points.last?.value }
        var average: Double? { points.isEmpty ? nil : points.map(\.value).reduce(0, +) / Double(points.count) }
        var low: Double? { points.map(\.value).min() }
        var high: Double? { points.map(\.value).max() }
    }

    /// What is saved between launches so the screen can paint immediately.
    struct Snapshot: Codable {
        var hr: Metric, hrv: Metric, resp: Metric, skin: Metric, motion: Metric, stress: Metric
        var stepsLastHour: Int?
        var state: String?
        var newest: Date?
        var computed: Date
        var spo2: [Point]
        var spo2Onset: Int?
    }

    static let shared = LiveStats()
    private static let snapshotKey = "live.snapshot.v1"

    @Published var hr = Metric()
    @Published var hrv = Metric()
    @Published var resp = Metric()
    @Published var skin = Metric()
    @Published var motion = Metric()
    @Published var stress = Metric()
    @Published var stepsLastHour: Int?
    @Published var state: String?
    @Published var newest: Date?
    /// Your usual awake day (Baselines.Daytime); every live color compares with this.
    @Published var daytime: Baselines.Daytime? = Baselines.daytime
    /// When the values on screen were computed (nil = never).
    @Published var computed: Date?
    /// True while a background refresh is running.
    @Published var refreshing = false
    /// True until the first refresh of this app session finishes (values on screen come from the saved snapshot).
    @Published var fromCache = true
    /// Last main night's blood-oxygen readings (one per ~30 s measurement window), oldest first.
    @Published var spo2: [Point] = []
    /// Onset of the night `spo2` belongs to (so it is only recomputed when a new night arrives).
    @Published var spo2Onset: Int?

    private var timer: Timer?
    private var observer: NSObjectProtocol?

    private init() {
        // Small JSON (a few hundred points): fast enough to read synchronously so the first frame has data.
        if let data = UserDefaults.standard.data(forKey: Self.snapshotKey),
           let s = try? JSONDecoder().decode(Snapshot.self, from: data) {
            apply(s)
        }
        // Warm up shortly after launch so Live is already fresh the first time it's opened.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.refresh() }
    }

    func start() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.refresh() }
        if observer == nil {
            observer = NotificationCenter.default.addObserver(forName: .baselinesUpdated, object: nil, queue: .main) {
                [weak self] _ in self?.daytime = Baselines.daytime
            }
        }
        Baselines.refreshDaytimeIfNeeded()
    }

    func stop() { timer?.invalidate(); timer = nil }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    private func apply(_ s: Snapshot) {
        hr = s.hr; hrv = s.hrv; resp = s.resp; skin = s.skin; motion = s.motion; stress = s.stress
        stepsLastHour = s.stepsLastHour; state = s.state; newest = s.newest; computed = s.computed
        spo2 = s.spo2; spo2Onset = s.spo2Onset
    }

    private var snapshot: Snapshot {
        Snapshot(hr: hr, hrv: hrv, resp: resp, skin: skin, motion: motion, stress: stress,
                 stepsLastHour: stepsLastHour, state: state, newest: newest, computed: computed ?? Date(),
                 spo2: spo2, spo2Onset: spo2Onset)
    }

    /// How current a metric's newest point is, in words for the screen (nil note = current).
    func freshness(_ m: Metric) -> LiveFreshness {
        guard let last = m.points.last?.date else {
            let loading = refreshing || computed == nil
            return LiveFreshness(note: loading ? "Loading recent readings…" : nil, old: false)
        }
        let age = Date().timeIntervalSince(last)
        if age > 4 * 60 {
            let when = Calendar.current.isDateInToday(last)
                ? last.formatted(date: .omitted, time: .shortened)
                : last.formatted(.dateTime.weekday(.abbreviated).hour().minute())
            return LiveFreshness(note: "Last reading " + when + " · updating", old: age > 65 * 60)
        }
        if refreshing && fromCache { return LiveFreshness(note: "Updating…", old: false) }
        return LiveFreshness(note: nil, old: false)
    }

    func refresh() {
        guard !refreshing else { return }
        refreshing = true
        let nights = Engine.shared.nights
        let knownSpO2Onset = spo2Onset
        DispatchQueue.global(qos: .userInitiated).async {
            let now = Int(Date().timeIntervalSince1970)
            let rows = Engine.load(from: now - 3600, to: now)
            var hr = Metric(), hrv = Metric(), resp = Metric(), skin = Metric(), motion = Metric(), stress = Metric()
            for s in Stress.minutes(rows[...], nights: nights) {
                if let v = s.value { stress.points.append(Point(date: s.date, value: v)) }
            }
            var byMinute: [Int: [(RecordHeader, R18)]] = [:]
            for r in rows { byMinute[Int(r.0.unix) / 60, default: []].append(r) }
            let minutes = byMinute.keys.sorted()
            for m in minutes {
                let rs = byMinute[m]!
                let d = Date(timeIntervalSince1970: TimeInterval(m * 60))
                let hrs = rs.map { Double($0.1.heartRate) }.filter { (25...230).contains($0) }
                if !hrs.isEmpty { hr.points.append(Point(date: d, value: hrs.reduce(0, +) / Double(hrs.count))) }
                let temps = rs.compactMap { $0.1.skinTempC }
                if !temps.isEmpty { skin.points.append(Point(date: d, value: temps.reduce(0, +) / Double(temps.count))) }
                let acc = rs.map { Double($0.1.dynamicAccelG) }.filter { $0.isFinite && $0 >= 0 && $0 < 16 }
                if !acc.isEmpty { motion.points.append(Point(date: d, value: acc.reduce(0, +) / Double(acc.count))) }
            }
            // HRV: rolling 5-minute RMSSD, one point per minute
            for m in minutes {
                let rr = (m - 4...m).flatMap { byMinute[$0]?.flatMap { $0.1.rrMs } ?? [] }
                if let v = Whoop5Experimental.rmssdMs(rr) {
                    hrv.points.append(Point(date: Date(timeIntervalSince1970: TimeInterval(m * 60)), value: v))
                }
            }
            // Breathing: one estimate per minute of beat-to-beat data
            let firstT = rows.first.map { Int($0.0.unix) } ?? now
            for w in Whoop5Experimental.respiratoryRate(rows.flatMap { $0.1.rrMs }) {
                if let b = w.breathsPerMin, (w.peakFraction ?? 0) > 0.1 {
                    resp.points.append(Point(date: Date(timeIntervalSince1970: TimeInterval(firstT) + w.endS), value: b))
                }
            }
            var steps = 0, prev: Int? = nil
            for (_, r) in rows {
                let c = Int(r.stepCounter)
                if let p = prev, c > p, c - p < 400 { steps += c - p }
                prev = c
            }
            // Without band history (token lock), fall back to the live heart-rate stream saved on the phone for
            // HR, HRV and breathing (the live stream carries beat-to-beat intervals too).
            if hr.points.isEmpty || hrv.points.isEmpty || resp.points.isEmpty {
                Self.liveFallback(from: now - 3600, to: now, hr: &hr, hrv: &hrv, resp: &resp)
            }
            // Last night's blood oxygen: only recomputed when a new night shows up (it's a whole night of data).
            var spo2: [Point]? = nil
            let lastNight = nights.last { $0.isNap != true }
            if let n = lastNight, n.onset != knownSpO2Onset {
                spo2 = Self.spo2Readings(n)
            }
            let newest = rows.last.map { Date(timeIntervalSince1970: TimeInterval($0.0.unix)) }
            let state = rows.last.map { $0.1.bandState.capitalized }
            DispatchQueue.main.async {
                // Keep the last known values of anything that came back empty, rather than blanking the panel.
                if !hr.points.isEmpty { self.hr = hr }
                if !hrv.points.isEmpty { self.hrv = hrv }
                if !resp.points.isEmpty { self.resp = resp }
                if !skin.points.isEmpty { self.skin = skin }
                if !motion.points.isEmpty { self.motion = motion }
                if !stress.points.isEmpty { self.stress = stress }
                if !rows.isEmpty { self.stepsLastHour = steps }
                if let newest { self.newest = newest }
                if let state { self.state = state }
                if let spo2, let n = lastNight { self.spo2 = spo2; self.spo2Onset = n.onset }
                self.daytime = Baselines.daytime
                self.computed = Date()
                self.refreshing = false
                self.fromCache = false
                let snap = self.snapshot
                DispatchQueue.global(qos: .utility).async {
                    if let data = try? JSONEncoder().encode(snap) {
                        UserDefaults.standard.set(data, forKey: Self.snapshotKey)
                    }
                }
            }
        }
    }

    /// HR / HRV / breathing from the phone's saved live heart-rate stream (`live_hr`), for whichever are empty.
    private static func liveFallback(from: Int, to: Int, hr: inout Metric, hrv: inout Metric, resp: inout Metric) {
        let live = Store.shared.liveHR(from: from, to: to)
        guard !live.isEmpty else { return }
        var hrByMin: [Int: [Int]] = [:], rrByMin: [Int: [Int]] = [:]
        for s in live {
            hrByMin[s.unix / 60, default: []].append(s.hr)
            if !s.rr.isEmpty { rrByMin[s.unix / 60, default: []].append(contentsOf: s.rr) }
        }
        if hr.points.isEmpty {
            for m in hrByMin.keys.sorted() {
                let v = hrByMin[m]!
                hr.points.append(Point(date: Date(timeIntervalSince1970: TimeInterval(m * 60)),
                                       value: Double(v.reduce(0, +)) / Double(v.count)))
            }
        }
        if hrv.points.isEmpty {
            for m in rrByMin.keys.sorted() {
                let rr = (m - 4...m).flatMap { rrByMin[$0] ?? [] }
                if let v = Whoop5Experimental.rmssdMs(rr) {
                    hrv.points.append(Point(date: Date(timeIntervalSince1970: TimeInterval(m * 60)), value: v))
                }
            }
        }
        if resp.points.isEmpty, let first = live.first(where: { !$0.rr.isEmpty }) {
            for w in Whoop5Experimental.respiratoryRate(live.flatMap { $0.rr }) {
                if let b = w.breathsPerMin, (w.peakFraction ?? 0) > 0.1 {
                    resp.points.append(Point(date: Date(timeIntervalSince1970: TimeInterval(first.unix) + w.endS),
                                             value: b))
                }
            }
        }
    }

    /// One SpO₂ value per band measurement window during a night.
    private static func spo2Readings(_ n: Night) -> [Point] {
        let rows = Engine.load(from: n.onset, to: n.wake)
        return Whoop5Experimental.spo2Windows(rows).compactMap { w in
            w.spo2Percent.map { Point(date: Date(timeIntervalSince1970: TimeInterval(w.startUnix)), value: $0) }
        }
    }
}

struct LiveView: View {
    @EnvironmentObject var link: BandLink
    @EnvironmentObject var engine: Engine
    @ObservedObject private var stats = LiveStats.shared
    @State private var tab = Tab.heart

    enum Tab: String, CaseIterable, Identifiable {
        case heart = "Heart", strain = "Strain", stress = "Stress", hrv = "HRV", breath = "Breathing",
             spo2 = "Blood oxygen", skin = "Skin temp", move = "Movement"
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .heart: return "heart.fill"
            case .strain: return "bolt.heart.fill"
            case .stress: return "brain.head.profile"
            case .hrv: return "waveform.path.ecg"
            case .breath: return "lungs.fill"
            case .spo2: return "drop.fill"
            case .skin: return "thermometer.medium"
            case .move: return "figure.walk"
            }
        }
    }

    struct Sample: Identifiable { let id = UUID(); let t: Date; let hr: Int }
    @State private var samples: [Sample] = []
    @State private var heartSelection: Date?

    private var zone: (Int, Color) {
        guard let hr = link.liveHR else { return (0, .gray) }
        let z = HeartZones.zone(Double(hr), nights: engine.nights)
        return (z, HeartZones.color(z))
    }

    // Everything on this screen compares with your usual DAYTIME average (awake, not exercising, last 14 days).
    private var hrvNow: Double? { link.liveRMSSD ?? stats.hrv.latest }
    private func verdict(_ v: Double?, _ k: LiveColors.Kind) -> LiveColors.Verdict {
        LiveColors.verdict(v, k, daytime: stats.daytime)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    LiveTabBar(tab: $tab)
                    tabContent
                }
                .padding()
            }
            .background(LiveBackdrop(tint: tab == .heart ? zone.1 : Theme.accent))
            .navigationTitle("Live")
            .onAppear {
                link.setLive(true); link.syncNow(); stats.start(); DayTracker.shared.refresh()
                seedSamples()
            }
            .onDisappear { link.setLive(false); stats.stop() }
            .onReceive(link.$liveHR.compactMap { $0 }) { hr in
                samples.append(Sample(t: Date(), hr: hr))
                if samples.count > 600 { samples.removeFirst(samples.count - 600) }
            }
        }
    }

    /// Fill the live heart trace with the last 10 minutes saved on the phone, so it never starts empty.
    private func seedSamples() {
        guard samples.isEmpty else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let now = Int(Date().timeIntervalSince1970)
            let saved = Store.shared.liveHR(from: now - 600, to: now).map {
                Sample(t: Date(timeIntervalSince1970: TimeInterval($0.unix)), hr: $0.hr)
            }
            DispatchQueue.main.async {
                guard !saved.isEmpty else { return }
                let cut = saved.last!.t
                samples = saved + samples.filter { $0.t > cut }
            }
        }
    }

    @ViewBuilder private var tabContent: some View {
        switch tab {
        case .heart: heart
        case .strain: strainTab
        case .stress: stressTab
        case .hrv: hrvPanel
        case .breath: breathPanel
        case .spo2: LiveSpO2Panel(stats: stats, nights: engine.nights)
        case .skin: skinPanel
        case .move: movePanel
        }
    }

    // MARK: tabs

    private var strainTab: some View {
        VStack(spacing: 12) {
            LiveInfoStrip(metrics: [.strain, .calories, .steps, .heartZones])
            LiveStrainPanel()
            LiveAbout(.strain)
        }
    }

    private var stressTab: some View {
        VStack(spacing: 16) {
            MetricPanel(title: "Stress", unit: Stress.label(stats.stress.latest), metric: stats.stress,
                        decimals: 0, color: Stress.color(stats.stress.latest),
                        note: Stress.baselineLine(engine.nights) + "\n\n" + Stress.explanation,
                        info: .stress, freshness: stats.freshness(stats.stress),
                        emptyText: "Stress needs a few minutes of band data while you're still and awake.",
                        valueColor: Stress.color(stats.stress.latest),
                        averageColor: Stress.color(stats.stress.average),
                        legend: stressLegend,
                        usual: LiveColors.usual(.stress, stats.daytime))
            NavigationLink { BreatheView(keepLiveOnExit: true) } label: {
                Label("Breathe", systemImage: "wind")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: 12))
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
        }
    }

    private var hrvPanel: some View {
        let v = verdict(hrvNow, .hrv)
        return MetricPanel(title: "Heart rate variability", unit: "ms", metric: stats.hrv, decimals: 0,
                           color: v.color == .primary ? Theme.accent : v.color,
                           note: "Rolling 5-minute RMSSD from beat-to-beat intervals. Highest when you're calm and still. "
                               + LiveColors.footnote,
                           info: .hrv, freshness: link.liveRMSSD == nil ? stats.freshness(stats.hrv) : .current,
                           emptyText: "HRV needs a few minutes of beat-to-beat data from the band.",
                           nowOverride: link.liveRMSSD,
                           valueColor: v.color,
                           averageColor: verdict(stats.hrv.average, .hrv).color,
                           legend: v.words,
                           usual: LiveColors.usual(.hrv, stats.daytime))
    }

    private var breathPanel: some View {
        let v = verdict(stats.resp.latest, .breathing)
        return MetricPanel(title: "Respiratory rate", unit: "/min", metric: stats.resp, decimals: 1,
                           color: v.color == .primary ? Theme.accent : v.color,
                           note: "Breaths per minute, read from the rhythm in your heartbeat. Each estimate needs about "
                               + "a minute of beat-to-beat data, so it trails a minute or two behind. Most reliable "
                               + "while still. " + LiveColors.footnote,
                           info: .respiratoryRate, freshness: stats.freshness(stats.resp),
                           emptyText: "Breathing rate needs about a minute of steady beat-to-beat data. Keep the band "
                               + "on and stay still for a moment.",
                           valueColor: v.color,
                           averageColor: verdict(stats.resp.average, .breathing).color,
                           legend: v.words,
                           usual: LiveColors.usual(.breathing, stats.daytime))
    }

    private var skinPanel: some View {
        let v = verdict(stats.skin.latest, .skin)
        return MetricPanel(title: "Skin temperature", unit: "°C", metric: stats.skin, decimals: 2,
                           color: v.color == .primary ? Theme.accent : v.color,
                           note: "Wrist skin temperature, updated about every minute while this screen is open. "
                               + "Within 0.5 °C of your usual daytime temperature counts as normal; it also "
                               + "changes with the room. " + LiveColors.footnote,
                           info: .skinTemp, freshness: stats.freshness(stats.skin),
                           emptyText: "Skin temperature arrives with the next band sync (about once a minute).",
                           valueColor: v.color,
                           averageColor: verdict(stats.skin.average, .skin).color,
                           legend: v.words,
                           usual: LiveColors.usual(.skin, stats.daytime))
    }

    private var movePanel: some View {
        let v = verdict(stats.motion.latest, .movement)
        return MetricPanel(title: "Movement", unit: "g", metric: stats.motion, decimals: 3, color: Theme.accent,
                           note: movementNote,
                           info: .steps, freshness: stats.freshness(stats.motion),
                           emptyText: "Movement arrives with the next band sync (about once a minute).",
                           valueColor: v.color,
                           averageColor: verdict(stats.motion.average, .movement).color,
                           legend: v.words,
                           usual: LiveColors.usual(.movement, stats.daytime))
    }

    // MARK: heart

    /// Live heart rate up top, then the live trace, then the last-hour summary of everything.
    private var heart: some View {
        VStack(spacing: 18) {
            LivePanelHeader(title: "Heart rate", info: .heartRate, live: link.liveHR != nil)
            heroCard
            LiveVsUsualChips(items: chipItems)
            HStack {
                stat("HRV (rolling)", hrvNow.map { String(format: "%.0f ms", $0) } ?? "–",
                     color: verdict(hrvNow, .hrv).color, info: .hrv)
                stat("Beat-to-beat", link.liveRR.isEmpty ? "–" : link.liveRR.map(String.init).joined(separator: ", ") + " ms")
            }
            heartChartCard
            lastHour
            LiveAbout(.heartRate)
        }
    }

    private var heroCard: some View {
        let live = link.liveHR
        let shown: Int? = live ?? stats.hr.latest.map { Int($0.rounded()) }
        let reserve = shown.map { HeartZones.reservePercent(Double($0), nights: engine.nights) / 100 } ?? 0
        let caption: String = live != nil ? "bpm · zone \(zone.0)" : (shown == nil ? "waiting for the band" : "bpm · last reading")
        return VStack(spacing: 12) {
            LiveHeartHero(bpm: live, shown: shown, color: live == nil ? Color.gray : zone.1,
                          reserve: reserve, caption: caption)
            if live == nil, let last = stats.hr.points.last?.date {
                LiveUpdatingLabel(text: "Last reading " + last.formatted(date: .omitted, time: .shortened)
                                  + " · waiting for live heart rate")
            }
            zoneLegend
            heartVerdict
        }
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity)
        .background(LiveGlowCard(tint: live == nil ? Theme.accent : zone.1))
    }

    private var chipItems: [LiveChipItem] {
        [
            chip("Heart", link.liveHR.map(Double.init) ?? stats.hr.latest, .heartRate, "%.0f"),
            chip("HRV", hrvNow, .hrv, "%.0f ms"),
            chip("Breathing", stats.resp.latest, .breathing, "%.1f"),
            chip("Skin", stats.skin.latest, .skin, "%.1f°"),
            chip("Stress", stats.stress.latest, .stress, "%.0f"),
        ]
    }

    private func chip(_ name: String, _ v: Double?, _ k: LiveColors.Kind, _ format: String) -> LiveChipItem {
        let verdict = verdict(v, k)
        let value: String = v.map { String(format: format, $0) } ?? "–"
        return LiveChipItem(name: name, value: value, color: verdict.color, words: verdict.words)
    }

    private var stressLegend: String? {
        guard let avg = stats.stress.average else { return nil }
        return "1-hour average: " + Stress.label(avg).lowercased() + " · " + verdict(avg, .stress).words
    }

    private var movementNote: String {
        var t = "Average motion intensity per minute"
        if let s = stats.stepsLastHour { t += " · \(s) steps in the last hour" }
        if let st = stats.state { t += " · band state: \(st)" }
        return t + ". " + LiveColors.footnote
    }

    /// Live heart rate vs your usual daytime heart rate, in words (the number itself is colored by zone).
    private var heartVerdict: some View {
        let v = verdict(link.liveHR.map(Double.init) ?? stats.hr.latest, .heartRate)
        return HStack(spacing: 6) {
            Circle().fill(v.color).frame(width: 8, height: 8)
            Text(v.words).font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(.top, 2)
    }

    private func heartBubble(_ s: Sample) -> String {
        let time: String = s.t.formatted(.dateTime.hour().minute().second())
        return time + " · \(s.hr) bpm"
    }

    /// Live trace when there is one, otherwise the last hour per minute (so the card is never empty).
    private var heartChartCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(samples.isEmpty ? "HEART RATE · LAST 60 MIN" : "HEART RATE · LIVE")
                .font(.caption.weight(.bold)).tracking(1).foregroundStyle(.secondary)
            if samples.isEmpty && !stats.hr.points.isEmpty {
                LiveMetricChart(title: "Heart rate", unit: "bpm", points: stats.hr.points, decimals: 0,
                            color: Theme.red, average: nil, usual: nil)
                    .frame(height: 170)
            } else if samples.isEmpty {
                LiveEmptyChart(text: "The live trace starts as soon as the band streams heart rate.")
                    .frame(height: 170)
            } else {
                heartChart.frame(height: 170)
            }
        }
        .padding()
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
    }

    /// Live heart rate; drag a finger across it to read the exact value and time.
    private var heartChart: some View {
        let picked = ChartScrub.nearest(samples, to: heartSelection) { $0.t }
        let lineColor: Color = link.liveHR == nil ? Theme.red : zone.1
        let bubble: String = picked.map { heartBubble($0) } ?? ""
        return Chart {
            ForEach(samples) { s in
                LineMark(x: .value("Time", s.t), y: .value("HR", s.hr))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(lineColor)
                    .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round))
            }
            if let p = picked {
                ScrubMarker(x: p.t, y: p.hr, text: bubble, color: lineColor)
            }
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .chartScrub($heartSelection)
    }

    private var lastHour: some View {
        let hrV = verdict(stats.hr.average, .heartRate), hrvV = verdict(stats.hrv.average, .hrv)
        let respV = verdict(stats.resp.average, .breathing), skinV = verdict(stats.skin.average, .skin)
        let stressV = verdict(stats.stress.average, .stress)
        let stressNote = stats.stress.average.map { Stress.label($0).lowercased() + " · " + stressV.words }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("LAST HOUR").font(.caption.weight(.bold)).tracking(1).foregroundStyle(.secondary)
                Spacer()
                if stats.refreshing && stats.fromCache { LiveUpdatingLabel(text: "Updating…") }
            }
            hourRow("Heart rate", stats.hr, "bpm", 0, color: hrV.color, note: hrV.words)
            hourRow("HRV", stats.hrv, "ms", 0, color: hrvV.color, note: hrvV.words)
            hourRow("Breathing", stats.resp, "/min", 1, color: respV.color, note: respV.words)
            hourRow("Skin temperature", stats.skin, "°C", 2, color: skinV.color, note: skinV.words)
            hourRow("Stress", stats.stress, "/100", 0, color: Stress.color(stats.stress.average), note: stressNote)
            HStack {
                Text("Steps"); Spacer()
                Text(stats.stepsLastHour.map(String.init) ?? "–").fontWeight(.semibold).monospacedDigit()
            }
            Text(LiveColors.footnote + " The big heart-rate number is colored by zone.")
                .font(.caption).foregroundStyle(.secondary)
            if let n = stats.newest {
                Text("Band data up to " + n.formatted(date: .omitted, time: .shortened))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding()
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
    }

    /// Zone key under the big number, so the color is never the only signal.
    private var zoneLegend: some View {
        HStack(spacing: 10) {
            ForEach(1...5, id: \.self) { z in
                HStack(spacing: 3) {
                    Circle().fill(HeartZones.color(z)).frame(width: 7, height: 7)
                    Text("\(z)").font(.caption2.weight(z == zone.0 ? .bold : .regular))
                        .foregroundStyle(z == zone.0 ? Color.primary : Color.secondary)
                }
            }
            Text("zones · % of heart-rate reserve").font(.caption2).foregroundStyle(.secondary)
            MetricInfoButton(.heartZones).font(.caption)
        }
    }

    private func hourRow(_ name: String, _ m: LiveStats.Metric, _ unit: String, _ d: Int,
                         color: Color = .primary, note: String? = nil) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                if let note { Text(note).font(.caption2).foregroundStyle(.secondary) }
            }
            Spacer()
            Text(m.average.map { String(format: "%.\(d)f %@", $0, unit) } ?? "–").fontWeight(.semibold).monospacedDigit()
                .foregroundStyle(m.average == nil ? Color.primary : color)
            Text(m.low.map { l in String(format: "%.\(d)f–%.\(d)f", l, m.high ?? l) } ?? "")
                .font(.caption).foregroundStyle(.secondary).monospacedDigit().frame(minWidth: 70, alignment: .trailing)
        }
    }

    private func stat(_ name: String, _ value: String, color: Color = .primary, info: MetricInfo? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(name.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                if let info { MetricInfoButton(info).font(.caption2) }
            }
            Text(value).font(.title3.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
                .foregroundStyle(color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
    }
}

/// Live values vs your usual DAYTIME average (Baselines.Daytime), always as color + words so color is never the
/// only signal: "normal for you", "above your usual", "below your usual".
enum LiveColors {
    enum Kind { case heartRate, hrv, breathing, skin, movement, stress }
    struct Verdict { let color: Color; let words: String }

    static let footnote = "Colors compare with your usual daytime average (awake and not exercising, last 14 days): "
        + "green = normal for you or better, yellow = a bit off, red = clearly off."

    /// The usual daytime value for a kind, once the baseline has at least 2 days.
    static func usual(_ k: Kind, _ d: Baselines.Daytime?) -> Double? {
        guard let d, d.days >= Baselines.minDaytimeDays else { return nil }
        switch k {
        case .heartRate: return d.hr
        case .hrv: return d.hrv
        case .breathing: return d.resp
        case .skin: return d.skin
        case .movement: return d.motion
        case .stress: return d.stress
        }
    }

    /// How far from usual still counts as normal (relative, except skin temperature and stress: absolute).
    private static func tolerance(_ k: Kind, usual u: Double) -> Double {
        switch k {
        case .heartRate: return 0.10 * abs(u)
        case .hrv: return 0.20 * abs(u)
        case .breathing: return 0.10 * abs(u)
        case .skin: return 0.5
        case .movement: return 0.5 * abs(u)
        case .stress: return 15
        }
    }

    /// Which direction is the good one (nil = neither: only "normal" is green).
    private static func higherIsBetter(_ k: Kind) -> Bool? {
        switch k {
        case .hrv: return true
        case .heartRate, .breathing, .stress: return false
        case .skin, .movement: return nil
        }
    }

    private static func format(_ v: Double, _ k: Kind) -> String {
        switch k {
        case .heartRate: return String(format: "%.0f bpm", v)
        case .hrv: return String(format: "%.0f ms", v)
        case .breathing: return String(format: "%.1f /min", v)
        case .skin: return String(format: "%.1f °C", v)
        case .movement: return String(format: "%.3f g", v)
        case .stress: return String(format: "%.0f", v)
        }
    }

    static func verdict(_ value: Double?, _ k: Kind, daytime d: Baselines.Daytime?) -> Verdict {
        guard let d, d.days >= Baselines.minDaytimeDays else {
            return Verdict(color: .primary, words: Baselines.learningText(d))
        }
        guard let u = usual(k, d) else { return Verdict(color: .primary, words: "no daytime usual for this yet") }
        let usualText = format(u, k)
        guard let v = value else { return Verdict(color: .primary, words: "your usual " + usualText) }
        let diff = v - u, tol = tolerance(k, usual: u)
        if abs(diff) <= tol { return Verdict(color: Theme.green, words: "normal for you (usual " + usualText + ")") }
        let up = diff > 0
        let words = (up ? "above your usual (" : "below your usual (") + usualText + ")"
        if k == .movement { return Verdict(color: Theme.accent, words: words) }      // more or less movement: neutral
        if let good = higherIsBetter(k), good == up { return Verdict(color: Theme.green, words: words) }
        return Verdict(color: abs(diff) <= 2 * tol ? Theme.yellow : Theme.red, words: words)
    }
}
