import Foundation
import Whoop5Protocol

/// Turns raw band seconds into nights and days. Same methods as the PC lab (analysis.py), see docs/scoring-notes.md.
/// Runs off the main thread; the UI only ever reads the finished `Night` summaries.
final class Engine: ObservableObject {
    static let shared = Engine()

    /// Main sleeps only (each starts a new day). Naps are kept separately and never reset the day.
    @Published private(set) var nights: [Night] = Store.shared.nights().filter { $0.isNap != true }
    @Published private(set) var naps: [Night] = Store.shared.nights().filter { $0.isNap == true }
    @Published private(set) var whoopDays: [WhoopDay] = Store.shared.whoopDays()
    @Published private(set) var busy = false

    private let work = DispatchQueue(label: "bandlab.engine", qos: .utility)
    private var lastAuto = Date.distantPast
    private static let onsetLagS = 14 * 60 + 6
    static let rhrOffset = 4.9
    private static let nightMergeS = 2 * 3600

    init() {
        NotificationCenter.default.addObserver(forName: .bandSynced, object: nil, queue: nil) { [weak self] _ in
            // syncs run every minute while Live is open: rescore at most every 10 minutes
            guard let self, Date().timeIntervalSince(self.lastAuto) > 600 else { return }
            self.lastAuto = Date()
            self.recompute()
        }
    }

    func reloadWhoop() { whoopDays = Store.shared.whoopDays() }

    /// Recompute nights from the last `days` of raw data (default: since the day before the newest saved night).
    /// Bump when the scoring formulas change: every stored night is rescored once.
    static let scoreVersion = 3

    func recompute(days: Int? = nil) {
        var days = days
        if UserDefaults.standard.integer(forKey: "scoreVersion") < Self.scoreVersion {
            days = 60
            UserDefaults.standard.set(Self.scoreVersion, forKey: "scoreVersion")
        }
        work.async {
            DispatchQueue.main.async { self.busy = true }
            let now = Int(Date().timeIntervalSince1970)
            let newest = Store.shared.nights(limit: 1).last?.onset ?? 0
            let from = days.map { now - $0 * 86_400 } ?? max(newest - 86_400, now - 21 * 86_400)
            let records = Self.load(from: from - 3600, to: now)
            var computed = self.computeNights(records)
            let live = HRSleep.liveMinutes(from: from - 3600, to: now)
            computed = HRSleep.addNights(to: computed, records: records, live: live, stored: Store.shared.nights(), now: now)
            let previous = Store.shared.nights().filter { $0.onset < from - 3600 && $0.isNap != true }
            // The first raw second actually on the phone (older raw data is pruned), plus a 10-minute margin.
            let firstSecond: Int? = [records.first.map { Int($0.0.unix) }, live.keys.min().map { $0 * 60 }].compactMap { $0 }.min()
            let firstRaw = firstSecond.map { $0 + 600 } ?? from
            computed = Self.replaceOverlapping(computed, loadedFrom: max(from - 3600, firstRaw))
            computed = self.score(computed, previous: previous)
            computed.forEach(Store.shared.saveNight)
            Store.shared.prune(keepDays: Settings.rawRetentionDays)
            let all = Store.shared.nights()
            // Morning summary notification once a new main night is scored (also when BLE-woken in the background).
            let lastLive: Int? = live.keys.max().map { $0 * 60 }
            MorningSummary.check(nights: all, dataUntil: [records.last.map { Int($0.0.unix) }, lastLive].compactMap { $0 }.max())
            DispatchQueue.main.async {
                self.nights = all.filter { $0.isNap != true }
                self.naps = all.filter { $0.isNap == true }
                self.busy = false
            }
        }
    }

    /// A night is stored under its onset, so when a re-run finds a different onset for the same sleep (data that
    /// arrived later, a wake-up split differently) the old copy would stay next to the new one and both would count.
    /// The new one wins when its raw data was fully loaded; a stored night that began before the loaded data is kept
    /// instead (the re-run only saw part of it).
    static func replaceOverlapping(_ computed: [Night], loadedFrom lo: Int) -> [Night] {
        let stored = Store.shared.nights().filter { $0.wake >= lo }
        var keep: [Night] = []
        for n in computed {
            let clash = stored.filter { $0.onset != n.onset && $0.onset < n.wake && n.onset < $0.wake }
            if clash.contains(where: { $0.onset < lo }) { continue }
            clash.forEach { Store.shared.deleteNight(onset: $0.onset) }
            keep.append(n)
        }
        return keep
    }

    // MARK: raw -> nights

    static func load(from: Int, to: Int) -> [(RecordHeader, R18)] {
        Store.shared.rawRecords(layout: 18, from: from, to: to).compactMap { raw in
            if case let .record(h, .biometric(r))? = try? Whoop5Decoder.decode(raw) { return (h, r) }
            return nil
        }
    }

    struct StoredDay: Identifiable {
        var id: Date { start }
        let start: Date
        let hours: Double
        let sleepHours: Double
    }

    /// How much band data is saved for each of the last `n` calendar days, newest first (slow: call off the main thread).
    static func storedDays(_ n: Int) -> [StoredDay] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        return (0..<n).compactMap { back -> StoredDay? in
            guard let a = cal.date(byAdding: .day, value: -back, to: today),
                  let b = cal.date(byAdding: .day, value: 1, to: a) else { return nil }
            return autoreleasepool {
                let rows = load(from: Int(a.timeIntervalSince1970), to: Int(b.timeIntervalSince1970) - 1)
                let asleep = rows.filter { $0.1.bandState == "SLEEP" }.count
                return StoredDay(start: a, hours: Double(rows.count) / 3600, sleepHours: Double(asleep) / 3600)
            }
        }
    }

    private func computeNights(_ records: [(RecordHeader, R18)]) -> [Night] {
        guard !records.isEmpty else { return [] }
        let periods = Whoop5Experimental.sleepPeriods(records)
        var groups: [[Whoop5Experimental.SleepPeriod]] = []
        for p in periods {
            if let last = groups.last?.last, Int(p.onsetUnix) - Int(last.offsetUnix) < Self.nightMergeS {
                groups[groups.count - 1].append(p)
            } else {
                groups.append([p])
            }
        }
        // A nap = under 3 h in bed that either starts between 09:00 and 20:00, or ends within 6 h of a longer
        // (3 h+) sleep starting (an evening nap before a late bedtime). It never starts a new day: the day runs
        // from one main sleep to the next, so strain keeps building until you actually go to sleep.
        func inBed(_ g: [Whoop5Experimental.SleepPeriod]) -> Int { g.reduce(0) { $0 + $1.durationS } }
        func isNap(_ g: [Whoop5Experimental.SleepPeriod]) -> Bool {
            guard inBed(g) < 3 * 3600 else { return false }
            let hour = Calendar.current.component(.hour, from: Date(timeIntervalSince1970: TimeInterval(g[0].onsetUnix)))
            if (9..<20).contains(hour) { return true }
            let end = Int(g.last!.offsetUnix)
            return groups.contains { o in
                let start = Int(o[0].onsetUnix)
                return inBed(o) >= 3 * 3600 && start > end && start - end < 6 * 3600
            }
        }
        let times = records.map { Int($0.0.unix) }
        func slice(_ lo: Int, _ hi: Int) -> ArraySlice<(RecordHeader, R18)> {
            let a = times.partitionIndex { $0 >= lo }, b = times.partitionIndex { $0 > hi }
            return records[a..<max(a, b)]
        }
        var out: [Night] = []
        let hrMaxFit = Fitness.maxHR(nights)        // for workout detection (heart-rate reserve)
        for (i, g) in groups.enumerated() {
            let onsetBand = Int(g.first!.onsetUnix), wake = Int(g.last!.offsetUnix)
            let inBedS = g.reduce(0) { $0 + $1.durationS }
            let inside = slice(onsetBand, wake).filter { rec in
                g.contains { $0.onsetUnix <= rec.0.unix && rec.0.unix <= $0.offsetUnix }
            }
            // HRV + resting HR from 5-minute buckets
            var buckets: [Int: [(RecordHeader, R18)]] = [:]
            for r in inside { buckets[(Int(r.0.unix) - onsetBand) / 300, default: []].append(r) }
            var rmssds: [Double] = [], hrMeans: [Double] = []
            for (_, rows) in buckets {
                if let v = Whoop5Experimental.rmssdMs(rows.flatMap { $0.1.rrMs }) { rmssds.append(v) }
                let hrs = rows.map { Int($0.1.heartRate) }.filter { (25...230).contains($0) }
                if hrs.count >= 150 { hrMeans.append(Double(hrs.reduce(0, +)) / Double(hrs.count)) }
            }
            let resp = Whoop5Experimental.respiratoryRate(inside.flatMap { $0.1.rrMs }).compactMap(\.breathsPerMin)
            let temps = inside.compactMap { $0.1.skinTempC }
            let spo2Windows = Whoop5Experimental.spo2Windows(Array(inside))
            let spo2 = spo2Windows.compactMap(\.spo2Percent)
            let onset = onsetBand - Self.onsetLagS
            let nap = isNap(g)
            let nextMain = groups[(i + 1)...].first { !isNap($0) }
            let next = nap ? wake : nextMain.map { Int($0.first!.onsetUnix) - Self.onsetLagS } ?? (times.last ?? wake)
            let cycle = slice(onset, next)
            let mins = Self.perMinuteHR(cycle)
            let rhr = hrMeans.min().map { $0 + Self.rhrOffset }
            let strain = Self.dayStrain(cycle)
            let avgHR = mins.isEmpty ? nil : mins.values.reduce(0, +) / Double(mins.count)
            let hrMax = Profile.current.effectiveMaxHR, rest = rhr ?? 55
            let active = Double(mins.values.filter { ($0 - rest) / (hrMax - rest) >= 0.6 }.count)
            var night = Night(
                onset: onset, wake: wake, inBedMin: Double(inBedS) / 60, asleepMin: Double(inBedS) * 0.95 / 60,
                hrv: Self.median(rmssds), rhr: rhr,
                respRate: Self.median(resp), skinTempC: temps.isEmpty ? nil : temps.reduce(0, +) / Double(temps.count),
                skinTempDev: nil, spo2: spo2.isEmpty ? nil : spo2.reduce(0, +) / Double(spo2.count),
                sleepNeedMin: 0, sleepPerformance: 0, recovery: nil,
                dayStrain: strain,
                calories: Self.calories(hours: Double(next - onset) / 3600, avgHR: avgHR, strain: strain),
                source: "band", steps: Self.steps(cycle), avgHR: avgHR, maxHR: mins.values.max(),
                activeMin: active, isNap: nap)
            // sleep stages (estimate): stage shares of the asleep epochs applied to asleepMin
            let periods = g.map { (Int($0.onsetUnix), Int($0.offsetUnix)) }
            if let st = SleepStages.stage(slice(onsetBand, wake), periods: periods), st.asleepEpochs > 0 {
                let share = { (k: Int) in Double(st.counts[k]) / Double(st.asleepEpochs) }
                night.lightMin = night.asleepMin * share(1)
                night.deepMin = night.asleepMin * share(2)
                night.remMin = night.asleepMin * share(3)
                night.awakeMin = max(0, night.inBedMin - night.asleepMin)
                night.restorativePct = st.restorativePct
                night.hypnoStart = st.start
                night.hypnogram = SleepStages.encode(st.stages)
            }
            if let b = SleepBody.analyze(Array(inside), onset: onsetBand, spo2: spo2Windows) {
                night.positionTurns = b.turns
                night.positionStart = onsetBand
                night.positionTimeline = PositionCalibration.isCalibrated ? b.timeline : nil
                night.positionMinutes = b.minutes.isEmpty ? nil : b.minutes
                night.dipsByPosition = b.dipsByPosition.isEmpty ? nil : b.dipsByPosition
                night.movementBursts = b.bursts
                night.restlessMin = b.restlessMin
            }
            if !nap, let s = StandUpTest.find(Array(slice(wake, wake + 3 * 3600))) {
                night.standAt = s.at
                night.standBaseline = s.baseline
                night.standPeak = s.peak
                night.standSecondsToPeak = s.secondsToPeak
            }
            if let r = Rhythm.check(inside) {
                night.rhythmCheckedMin = r.checkedMin
                night.irregularMin = r.irregularMin
            }
            if let d = BreathingDips.count(spo2Windows) {
                night.spo2Readings = d.readings
                night.spo2Dips = d.dips
            }
            if !nap {
                night.workouts = WorkoutDetector.detect(minutes: mins, stepsPerMinute: WorkoutDetector.stepsPerMinute(cycle),
                                                        rest: rest, maxHR: hrMaxFit)
            }
            out.append(night)
        }
        return out
    }

    // MARK: scores

    private func score(_ new: [Night], previous: [Night]) -> [Night] {
        var history = previous
        var out: [Night] = []
        let whoop = whoopDays
        for var n in new {
            if n.isNap == true { out.append(n); continue }      // naps aren't scored as a night
            let prior = history.suffix(60)
            // sleep need: baseline + half of last night's shortfall (capped) + strain need
            let baseline = UserDefaults.standard.double(forKey: "sleepBaselineMin").nonZero ?? Self.baseNeedMin
            let last = history.last
            let debt = last.map { min(128, max(0, 0.5 * ($0.sleepNeedMin - $0.asleepMin))) } ?? 0
            let strainNeed = last?.dayStrain.map { Self.strainNeedMin($0) } ?? 0
            n.sleepNeedMin = baseline + debt + strainNeed
            n.sleepPerformance = Self.sleepPerformance(asleep: n.asleepMin, need: n.sleepNeedMin, consistency: Self.usualConsistency)
            // skin temp deviation vs the previous 30 nights
            let temps = prior.suffix(30).compactMap(\.skinTempC)
            if let t = n.skinTempC, temps.count >= 3 { n.skinTempDev = t - temps.reduce(0, +) / Double(temps.count) }
            // illness early warning: skin temp, resting HR, breathing rate vs the previous 30 nights
            n.illnessSigns = Illness.check(n, prior: Array(prior))?.signs
            // Recovery, fitted to WHOOP recovery scores in the PC lab: HRV vs usual (by far the biggest part), sleep
            // performance, resting HR and breathing rate vs usual. "Usual" = MEDIAN of the last 60 days (imported
            // WHOOP history and band nights together), so a few sick days don't skew it.
            let recent = Array(whoop.suffix(60))
            func usual(_ band: [Double?], _ w: [Double?]) -> Double? {
                let v = Array((w.compactMap { $0 } + band.compactMap { $0 }).suffix(60)).sorted()
                return v.count >= 3 ? v[v.count / 2] : nil
            }
            let hb = usual(prior.map(\.hrv), recent.map(\.hrv))
            let rb = usual(prior.map(\.rhr), recent.map(\.rhr))
            let pb = usual(prior.map { $0.sleepPerformance > 0 ? $0.sleepPerformance : nil }, recent.map(\.sleepPerformance))
            let qb = usual(prior.map(\.respRate), recent.map(\.respRate))
            if let hrv = n.hrv, hrv > 0, let base = hb, base > 0 {
                var z = 0.6019 + 3.9367 * log(hrv / base)
                if let rhr = n.rhr, let rb { z += -0.0090 * (rhr - rb) }
                if let pb { z += 0.3339 * (n.sleepPerformance - pb) / 10 }
                if let q = n.respRate, let qb { z += 0.0347 * (q - qb) }
                n.recovery = 100 / (1 + exp(-z))
            }
            history.append(n)
            out.append(n)
        }
        return out
    }

    /// Sleep performance, fitted to WHOOP sleep performance in the PC lab: mostly hours asleep vs
    /// need, plus sleep regularity. e.g. 68 % of need → 71, 85 % → 82, 100 % → 90.
    static func sleepPerformance(asleep: Double, need: Double, consistency: Double) -> Double {
        guard need > 0, asleep > 0 else { return 0 }
        let v = 269.1977 - 176.3049 * pow(asleep / need, -0.26) + 0.2096 * (consistency - 80)
        return min(100, max(0, v))
    }

    /// Default base sleep need (WHOOP need minus sleep debt, typical value), unless set in Settings.
    static let baseNeedMin = 486.0
    /// Typical sleep regularity, used until the band has enough nights to measure it.
    static let usualConsistency = 68.0

    static func strainNeedMin(_ s: Double) -> Double {
        25995.162137 * pow(s, 0.728090984) * exp(0.167421361 * s) / 60_000
    }

    /// Day strain (DS-E): load from minutes with mean HR >= 94, 0-21 scale.
    static func dayStrain(_ rows: ArraySlice<(RecordHeader, R18)>) -> Double? {
        let minutes = perMinuteHR(rows)
        guard !minutes.isEmpty else { return nil }
        let load = minutes.values.filter { $0 >= 94 }.reduce(0) { $0 + exp(0.065 * ($1 - 100)) }
        return min(21, 0.78115 * pow(load, 0.40855))
    }

    /// Calories: resting energy for every minute of the cycle + heart-rate based activity energy (Keytel) when
    /// HR is clearly above resting. Calibrated against WHOOP's numbers in the PC lab later.
    /// Calories for a stretch of the day, fitted to WHOOP calories in the PC lab:
    /// kcal = -705.8 × (hours/24) + 55.30 × hours + 0.4355 × hours × average HR + 119.09 × strain.
    /// It gets refit as band data accumulates.
    static func calories(hours: Double, avgHR: Double?, strain: Double?) -> Double? {
        guard hours > 0, let avg = avgHR else { return nil }
        let v = -705.809 * (hours / 24) + 55.3045 * hours + 0.4355 * hours * avg + 119.0871 * (strain ?? 0)
        return max(Profile.current.bmr * hours / 24, v)
    }

    /// Steps from the band's step counter: sum of forward increments (resets and jumps ignored).
    static func steps(_ rows: ArraySlice<(RecordHeader, R18)>) -> Int? {
        var total = 0, prev: Int? = nil
        for (_, r) in rows {
            let c = Int(r.stepCounter)
            if let p = prev, c > p, c - p < 400 { total += c - p }
            prev = c
        }
        return rows.isEmpty ? nil : total
    }

    /// Per-minute heart rate between two times, for detail charts (band history, else live seconds).
    static func minuteSeries(from: Int, to: Int) -> [(date: Date, hr: Double)] {
        let rows = load(from: from, to: to)
        let minutes = minutesWithLive(rows, from: from, to: to)
        return minutes.sorted { $0.key < $1.key }.map { (Date(timeIntervalSince1970: TimeInterval($0.key * 60)), $0.value) }
    }

    /// The band's own minutes, with the phone's saved live heart rate where the band has none.
    static func minutesWithLive(_ rows: [(RecordHeader, R18)], from: Int, to: Int) -> [Int: Double] {
        var sums: [Int: (Int, Int)] = [:]
        for s in Store.shared.liveHR(from: from, to: to) where (25...230).contains(s.hr) {
            let m = s.unix / 60, v = sums[m] ?? (0, 0)
            sums[m] = (v.0 + s.hr, v.1 + 1)
        }
        let live = sums.mapValues { Double($0.0) / Double($0.1) }
        return live.merging(perMinuteHR(rows[...])) { _, band in band }
    }

    static func perMinuteHR(_ rows: ArraySlice<(RecordHeader, R18)>) -> [Int: Double] {
        var sums: [Int: (Int, Int)] = [:]
        for (h, r) in rows where (25...230).contains(Int(r.heartRate)) {
            let m = Int(h.unix) / 60
            let s = sums[m] ?? (0, 0)
            sums[m] = (s.0 + Int(r.heartRate), s.1 + 1)
        }
        return sums.mapValues { Double($0.0) / Double($0.1) }
    }

    static func median(_ v: [Double]) -> Double? {
        guard !v.isEmpty else { return nil }
        let s = v.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }
}

private extension Double {
    var nonZero: Double? { self == 0 ? nil : self }
}

extension Array {
    /// Index of the first element satisfying `pred`, assuming the array is partitioned (binary search).
    func partitionIndex(where pred: (Element) -> Bool) -> Int {
        var lo = 0, hi = count
        while lo < hi {
            let mid = (lo + hi) / 2
            if pred(self[mid]) { hi = mid } else { lo = mid + 1 }
        }
        return lo
    }
}
