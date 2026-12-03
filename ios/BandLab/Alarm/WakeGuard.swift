import Combine
import CoreMotion
import Foundation
import SwiftUI
import Whoop5Protocol
#if canImport(AlarmKit)
import AlarmKit

@available(iOS 26.0, *)
struct WakeMetadata: AlarmMetadata {}
#endif

/// What a rehearsal saw, step by step (shown live on the Alarm screen and as the summary at the end).
struct RehearsalReport: Equatable {
    let started: Date
    let fire: Date                       // the rehearsal band alarm (start + 90 s)
    var bandArmed = false                // the band confirmed the rehearsal alarm
    var bandNote = ""                    // latest band reply while arming
    var bandRang: Date?                  // alarm-executed event seen from the band
    var backupsScheduled: Int?           // nil = still being set
    var backupsNote = ""
    var ringingSince: Date?
    var doubleTap: Date?
    var doubleTapPaused = false          // the double-tap came while ringing (so it paused the buzz)
    var upReason: String?                // "42 steps"
    var watch: String?                   // result of the stay-up check
    var finished: Date?
    var outcome: String?

    var running: Bool { finished == nil }
}

/// Makes sure you actually get up. Independent layers, so one failing never means oversleeping:
///  1. The band's own alarm rings at the set time — stored on the band, works with the phone off or far away.
///  2. iPhone system alarms (AlarmKit) at +2, +6, +10, +15, +20 and +30 min — ring like the Clock app, even on
///     silent or Focus. Each one only rings if you haven't proven you're up yet.
///  3. Anti-snooze: after the alarm, the app keeps re-buzzing the band every ~75 s until the band has counted
///     `stepsToDismiss` steps since the alarm — sensors only, there is no button. A double-tap on the band
///     pauses it for one minute.
///  4. Stay-up check: for `watchMinutes` after the steps are reached, 5 minutes in a row of no steps and almost
///     no movement (lying in bed, asleep or not) brings everything back and asks for the steps again. Sitting and
///     moving around (eating, getting ready) doesn't count as lying still.
/// An emergency control (press and hold 5 s) turns the alarm off for this morning — sick days, broken step count.
///  5. Smart wake (optional): in the window before the set time, rings early as soon as the band's data suggests a
///     lighter phase of sleep. The band's alarm at the set time stays armed as the hard deadline.
/// A rehearsal runs the whole sequence on a compressed clock, then puts the real alarm back.
final class WakeGuard: ObservableObject {
    static let shared = WakeGuard()

    enum Phase: Equatable {
        case idle
        case waiting(Date)                         // alarm armed for this time
        case ringing(Date)                         // ringing since (steps are counted from here)
        case watching(until: Date)                 // up — stay-up check until this time
        case up
    }

    /// UI copy of `current` (published on the main thread); the logic runs on the Bluetooth queue.
    @Published private(set) var phase: Phase = .idle
    private var current: Phase = .idle
    @Published private(set) var stepsSinceAlarm = 0
    /// Where the steps came from (the higher one counts): the band (via history sync, can lag ~1 min) and the
    /// iPhone's own motion chip (real time, when the phone is in your hand or pocket).
    @Published private(set) var bandSteps = 0
    @Published private(set) var phoneSteps = 0
    /// When the emergency off becomes available this morning (10 min after the alarm started ringing).
    @Published private(set) var emergencyUnlockAt: Date?
    static let emergencyLockMinutes = 10
    static let emergencyHoldSeconds: Double = 20
    private let pedometer = CMPedometer()
    private var phoneStepsLocal = 0                // Bluetooth-queue copy
    private var morningStart: Date?
    @Published private(set) var phoneBackupNote = ""
    @Published private(set) var pausedUntil = Date.distantPast
    /// The rehearsal in progress, or the last one's results (nil = none since launch).
    @Published private(set) var rehearsal: RehearsalReport?
    /// Why smart wake rang early this morning (shown on the wake-up screen).
    @Published private(set) var smartWakeNote: String?

    static let backupOffsetsMin = [2, 6, 10, 15, 20, 25, 30, 40, 50, 60, 75, 90]
    static let rehearsalBackupOffsetsMin = [3, 5]
    static let rehearsalWatchMinutes = 5
    static let stillMinutes = 5                    // lying still this long during the stay-up check rings again
    static let rehearsalStillMinutes = 2           // compressed for the rehearsal's 5-minute check
    private var upAt = Date.distantPast            // when the steps target was reached
    private var restLimit: (key: Int, accel: Double)?
    private var lastBuzz = Date.distantPast
    private var lastStepCheck = Date.distantPast
    private var lastRelapseCheck = Date.distantPast
    private var deferredFire: Date?               // next day's alarm, armed once this morning is over
    private var nextBandRing = Date.distantPast   // when the next strong band alarm goes on while you're not up
    private var bandRingingUntil = Date.distantPast
    private var lastNetCheck = Date.distantPast
    private var lastBandRing = Date.distantPast    // any band alarm (wake-up, extra, repeat) — its buzz isn't you moving

    /// The set time of the morning in progress.
    private var morningFire: Date? {
        get { UserDefaults.standard.object(forKey: "morningFire") as? Date }
        set { UserDefaults.standard.set(newValue, forKey: "morningFire") }
    }
    /// The set time you were confirmed up for (or turned off with the emergency control): never rung again.
    private var morningDoneFor: Date? {
        get { UserDefaults.standard.object(forKey: "morningDoneFor") as? Date }
        set { UserDefaults.standard.set(newValue, forKey: "morningDoneFor") }
    }
    /// Alarm times that were armed (last few), so the safety net only rings for alarms that really were set.
    private var armedMornings: [Date] {
        get { (UserDefaults.standard.array(forKey: "armedMornings") as? [Date]) ?? [] }
        set { UserDefaults.standard.set(Array(newValue.suffix(6)), forKey: "armedMornings") }
    }

    // rehearsal
    private var rehearsing = false
    private var rehearsalDeadline = Date.distantFuture
    private var noteWatch: AnyCancellable?
    private var eventObserver: NSObjectProtocol?

    // smart wake
    private var lastSmartCheck = Date.distantPast
    private var smartChecking = false
    private var smartBuzzUntil = Date.distantPast // the app plays the alarm pattern itself until then
    private var nightBaseline: (key: Int, lowHR: Double, accel: Double)?
    private let analysisQ = DispatchQueue(label: "bandlab.smartwake", qos: .utility)

    /// The set time smart wake rang early for (persisted across relaunches) until you're up.
    private var smartFiredFor: Date? {
        get { UserDefaults.standard.object(forKey: "smartFiredFor") as? Date }
        set { UserDefaults.standard.set(newValue, forKey: "smartFiredFor") }
    }
    /// Today's set time, skipped because smart wake already got you up before it.
    private var skipFire: Date? {
        get { UserDefaults.standard.object(forKey: "smartSkipFire") as? Date }
        set { UserDefaults.standard.set(newValue, forKey: "smartSkipFire") }
    }

    init() {
        // Survive app relaunches (iOS restores the app in the background for Bluetooth events).
        if let fire = UserDefaults.standard.object(forKey: "wakeFire") as? Date, Date().timeIntervalSince(fire) < 45 * 60 {
            current = Date() >= fire ? .ringing(fire) : .waiting(fire)
            phase = current
        }
        // The app was closed in the middle of a rehearsal: put the real alarm and backups back.
        if let started = UserDefaults.standard.object(forKey: "rehearsalStart") as? Date {
            UserDefaults.standard.removeObject(forKey: "rehearsalStart")
            var r = RehearsalReport(started: started, fire: started.addingTimeInterval(90))
            r.finished = Date()
            r.outcome = "Interrupted (the app was closed) — your real alarm was put back"
            rehearsal = r
            DispatchQueue.main.async { self.restoreRealAlarm() }
        }
        eventObserver = NotificationCenter.default.addObserver(forName: .bandEvent, object: nil, queue: nil) { [weak self] n in
            guard let self, let e = n.object as? BandEvent else { return }
            if e.number == 57 || e.name.contains("ALARM_EXECUTED") {
                self.lastBandRing = e.date
                self.bandAlarmRang(at: e.date)
            }
        }
    }

    /// The alarm is buzzing (steps are being counted).
    var isRinging: Bool { if case .ringing = current { return true } else { return false } }

    /// After the steps: the stay-up check is running.
    var watching: Bool { if case .watching = current { return true } else { return false } }

    /// The full-screen wake-up view is shown while this is true: while ringing and during the stay-up check.
    var ringing: Bool { isRinging || watching }

    var isRehearsing: Bool { rehearsing }

    /// "Hot" from the alarm time (or the start of the smart-wake window) until the morning is over, and during a
    /// rehearsal: the band syncs every minute meanwhile.
    var active: Bool {
        if rehearsing { return true }
        switch current {
        case let .ringing(since): return Date().timeIntervalSince(since) < 45 * 60
        case let .waiting(at):
            let c = AlarmConfig.current
            let lead = c.smartWake ? TimeInterval(c.smartWindowMin * 60) : 0
            return Date() >= at.addingTimeInterval(-lead)
        case .watching: return true
        default: return false
        }
    }

    private var backupIDs: [String] {
        get { UserDefaults.standard.stringArray(forKey: "backupAlarmIDs") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "backupAlarmIDs") }
    }

    // MARK: arming

    /// Called whenever the alarm is (re)armed on the band. During a morning in progress, tomorrow's alarm waits.
    func prepare(for fire: Date, config: AlarmConfig) {
        var fire = fire
        if let skip = skipFire {
            if Date() >= skip {
                skipFire = nil
            } else if abs(fire.timeIntervalSince(skip)) < 60 {
                // Smart wake already got you up today: keep today's set time off the band and arm the next one.
                guard let next = config.nextFire(after: skip) else { BandLink.shared.disableBandAlarm(); return }
                BandLink.shared.armBandAlarm(at: next, config: config)
                fire = next
            }
        }
        if rehearsing {
            // The real alarm comes back when the rehearsal ends. If something re-armed the band meanwhile
            // (e.g. a reconnect), put the rehearsal alarm back while there's still time.
            if case let .waiting(r) = current, r.timeIntervalSinceNow > 62 { BandLink.shared.armBandAlarm(at: r, config: config) }
            return
        }
        if isRinging || watching { deferredFire = fire; return }
        if case let .waiting(existing) = current, existing != fire,
           existing.timeIntervalSinceNow < 10 * 60, existing.timeIntervalSinceNow > -45 * 60 {
            deferredFire = fire              // today's alarm is imminent: keep it, arm the later one afterwards
            return
        }
        current = .waiting(fire)
        morningStart = nil
        if !armedMornings.contains(where: { abs($0.timeIntervalSince(fire)) < 60 }) { armedMornings += [fire] }
        publish { self.phase = .waiting(fire); self.stepsSinceAlarm = 0; self.smartWakeNote = nil; self.emergencyUnlockAt = nil }
        UserDefaults.standard.set(fire, forKey: "wakeFire")
        if config.phoneBackup { schedulePhoneBackups(fire: fire, offsets: Self.offsets(config)) } else { cancelPhoneBackups() }
    }

    func disarm() {
        if rehearsing {                            // the alarm was turned off mid-rehearsal
            rehearsing = false
            rehearsalDeadline = .distantFuture
            UserDefaults.standard.removeObject(forKey: "rehearsalStart")
            updateReport { $0.finished = Date(); $0.outcome = "Ended: the alarm was turned off" }
            publish { self.noteWatch = nil }
        }
        skipFire = nil
        smartFiredFor = nil
        smartBuzzUntil = .distantPast
        cancelPhoneBackups()
        deferredFire = nil
        current = .idle
        publish { self.phase = .idle; self.smartWakeNote = nil }
    }

    /// The band counted the steps: you're up.
    private func confirmUp(reason: String) {
        cancelPhoneBackups()
        BandLink.shared.stopBuzz()
        smartBuzzUntil = .distantPast
        let config = AlarmConfig.current
        BandLink.shared.noteFromGuard("wake guard: up (\(reason))")
        if !rehearsing {
            morningDoneFor = smartFiredFor ?? morningFire
            if smartFiredFor == nil && nextBandRing != .distantPast {
                BandLink.shared.disableBandAlarm()     // the repeat band alarm must not ring now that you're up
            }
        }
        nextBandRing = .distantPast
        bandRingingUntil = .distantPast
        if rehearsing { updateReport { $0.upReason = reason } }
        if let set = smartFiredFor {
            smartFiredFor = nil
            if Date() < set {
                // Up before the set time: the band's own alarm would still ring then. Turn it off for today and
                // put tomorrow's on the band instead.
                skipFire = set
                BandLink.shared.disableBandAlarm()
                if let next = config.nextFire(after: set) {
                    BandLink.shared.armBandAlarm(at: next, config: config)
                    deferredFire = next
                }
                BandLink.shared.noteFromGuard("smart wake: up before the set time — today's band alarm turned off")
            }
        }
        upAt = Date()
        lastRelapseCheck = Date()
        if config.antiSnooze && config.relapseWatch {
            let minutes = rehearsing ? Self.rehearsalWatchMinutes : config.watchMinutes
            let until = Date().addingTimeInterval(TimeInterval(minutes * 60))
            current = .watching(until: until)
            publish { self.phase = .watching(until: until) }
        } else {
            if rehearsing { updateReport { if $0.watch == nil { $0.watch = "Off in settings" } } }
            finish()
        }
    }

    /// The morning is over: arm tomorrow (or, after a rehearsal, put the real alarm back).
    private func finish() {
        smartFiredFor = nil
        smartBuzzUntil = .distantPast
        if rehearsing {
            if case .watching = current {
                updateReport { if $0.watch == nil { $0.watch = "Completed — you stayed up for \(Self.rehearsalWatchMinutes) min ✓" } }
            }
            endRehearsal(outcome: "Completed")
            return
        }
        current = .up
        nextBandRing = .distantPast
        publish { self.phase = .up }
        UserDefaults.standard.removeObject(forKey: "wakeFire")
        BandLink.shared.armAlarm(force: false)
        if let next = deferredFire {
            deferredFire = nil
            prepare(for: next, config: AlarmConfig.current)
        }
    }

    /// Double-tap on the band while it's ringing: quiet for one minute. It comes back until you're up.
    func doubleTap() {
        if rehearsing {
            let paused = isRinging
            updateReport { if $0.doubleTap == nil || (!$0.doubleTapPaused && paused) { $0.doubleTap = Date(); $0.doubleTapPaused = paused } }
        }
        guard isRinging else { return }
        let until = Date().addingTimeInterval(60)
        BandLink.shared.stopBuzz()
        BandLink.shared.noteFromGuard("wake guard: double-tap, paused 1 min")
        publish { self.pausedUntil = until }
        pausedLocal = until
    }
    private var pausedLocal = Date.distantPast

    // MARK: running (called from the Bluetooth heartbeat, also in the background)

    func tick(link: BandLink) {
        let now = Date()
        let config = AlarmConfig.current
        if rehearsing && now > rehearsalDeadline { endRehearsal(outcome: "Timed out after 20 min"); return }
        // SAFETY NET (3 Dec 2026: the band rang at 08:00 but the app never started waking you): whatever state the
        // app is in, if an alarm that was armed has passed in the last 90 minutes and you haven't been confirmed up,
        // start waking you now.
        if !rehearsing, !isRinging, !watching, now.timeIntervalSince(lastNetCheck) >= 5 {
            lastNetCheck = now
            if config.enabled, config.antiSnooze,
               let due = config.nextFire(after: now.addingTimeInterval(-90 * 60 - 30)), due <= now,
               !{ if case let .waiting(w) = current { return abs(w.timeIntervalSince(due)) < 60 } else { return false } }(),
               armedMornings.contains(where: { abs($0.timeIntervalSince(due)) < 60 }),
               morningDoneFor.map({ abs($0.timeIntervalSince(due)) > 60 }) ?? true,
               skipFire.map({ abs($0.timeIntervalSince(due)) > 60 }) ?? true {
                link.noteFromGuard("wake guard: \(Self.hhmm.string(from: due)) has passed and you're not up — waking you now (was \(current))")
                beginRinging(since: now, set: due)
                if config.phoneBackup { schedulePhoneBackups(fire: now, offsets: Self.offsets(config)) }
                return
            }
        }
        switch current {
        case let .waiting(at) where now >= at:
            beginRinging(since: at, set: at)
            link.noteFromGuard("wake guard: \(Self.hhmm.string(from: at)) — ringing, counting steps")
            if rehearsing { updateReport { $0.ringingSince = at } }
        case let .waiting(at):
            if !rehearsing && config.smartWake { smartWakeCheck(setTime: at, config: config, now: now) }
        case let .ringing(since):
            if now.timeIntervalSince(max(since, morningFire ?? since)) > 90 * 60 {   // from the set time
                link.noteFromGuard("wake guard: gave up after 90 min")
                if !rehearsing { morningDoneFor = morningFire }
                finish(); return
            }
            // Smart wake rang before the band's own alarm: the app plays the pattern for the whole ringing time.
            if now < smartBuzzUntil, now > pausedLocal, now.timeIntervalSince(lastBuzz) > max(8, config.patternSeconds * 6 + 1) {
                lastBuzz = now
                link.buzz(effects: config.effects, loops: 6)
            }
            guard config.antiSnooze else {
                if now.timeIntervalSince(since) > Double(config.durationSeconds) + 60 {
                    if !rehearsing { morningDoneFor = morningFire }
                    finish()
                }
                return
            }
            // Not up yet: put the band's own alarm on again (its strongest pattern) — it vibrates far harder and
            // longer than the app's buzzes and rings even if the phone goes quiet. Again and again until you're up.
            if !rehearsing, now >= nextBandRing {
                var strong = config
                strong.strength = .max
                strong.durationSeconds = max(config.durationSeconds, 120)
                let at = now.addingTimeInterval(65)
                BandLink.shared.armBandAlarm(at: at, config: strong)
                bandRingingUntil = at.addingTimeInterval(Double(strong.durationSeconds))
                nextBandRing = bandRingingUntil.addingTimeInterval(10)
                link.noteFromGuard("wake guard: not up yet — band alarm again at \(Self.hhmmss.string(from: at))")
            }
            // Between the band alarms the app buzzes too (every 20 s), unless paused by a double-tap.
            let bandBusy = now >= bandRingingUntil.addingTimeInterval(-Double(max(config.durationSeconds, 120))) && now < bandRingingUntil
            if now > pausedLocal, !bandBusy, now.timeIntervalSince(since) > Double(config.durationSeconds) + 5,
               now.timeIntervalSince(lastBuzz) > 20 {
                lastBuzz = now
                link.ringPattern(config)
            }
            if now.timeIntervalSince(lastStepCheck) > 15 {
                lastStepCheck = now
                let band = Self.steps(since: since)
                queryPhoneSteps(since: since)
                let phone = phoneStepsLocal
                let steps = max(band, phone)
                publish { self.stepsSinceAlarm = steps; self.bandSteps = band; self.phoneSteps = phone }
                if steps >= config.stepsToDismiss {
                    confirmUp(reason: "\(steps) steps (band \(band), iPhone \(phone))")
                }
            }
        case let .watching(until):
            if now > until { finish(); return }
            if now.timeIntervalSince(lastRelapseCheck) > 60 {
                lastRelapseCheck = now
                if lyingStill(minutes: rehearsing ? Self.rehearsalStillMinutes : Self.stillMinutes) {
                    link.noteFromGuard("wake guard: lying still — ringing again")
                    startMorning(now)
                    current = .ringing(now)
                    nextBandRing = now.addingTimeInterval(30)
                    lastBuzz = now
                    lastStepCheck = Date.distantPast
                    phoneStepsLocal = 0
                    publish { self.phase = .ringing(now); self.stepsSinceAlarm = 0; self.bandSteps = 0; self.phoneSteps = 0 }
                    link.ringPattern(config)
                    if rehearsing {
                        updateReport { $0.watch = "Caught you lying still — it rang again ✓"; $0.upReason = nil }
                        if config.phoneBackup { schedulePhoneBackups(fire: now, offsets: Self.rehearsalBackupOffsetsMin) }
                    } else if config.phoneBackup {
                        schedulePhoneBackups(fire: now.addingTimeInterval(-60), offsets: Self.backupOffsetsMin)
                    }
                }
            }
        default:
            break
        }
    }

    /// Start waking you: ringing from `since` for the alarm set at `set`. The band's own alarm is ringing now
    /// (or just did); the next strong band alarm follows when it has finished.
    private func beginRinging(since: Date, set: Date) {
        startMorning(since)
        morningFire = set
        current = .ringing(since)
        lastStepCheck = .distantPast
        let config = AlarmConfig.current
        let bandEnd = set.addingTimeInterval(Double(config.durationSeconds))
        bandRingingUntil = bandEnd
        nextBandRing = max(Date(), bandEnd.addingTimeInterval(10))
        publish { self.phase = .ringing(since) }
    }

    /// Starts this morning's clock for the emergency lock.
    private func startMorning(_ at: Date) {
        guard morningStart == nil else { return }
        morningStart = at
        phoneStepsLocal = 0
        let unlock = at.addingTimeInterval(rehearsing ? 30 : TimeInterval(Self.emergencyLockMinutes * 60))
        publish { self.emergencyUnlockAt = unlock; self.bandSteps = 0; self.phoneSteps = 0 }
    }

    /// Steps the iPhone itself counted since `since` (Core Motion keeps counting even while apps are suspended).
    private func queryPhoneSteps(since: Date) {
        guard CMPedometer.isStepCountingAvailable() else { return }
        pedometer.queryPedometerData(from: since, to: Date()) { [weak self] data, _ in
            guard let self, let n = data?.numberOfSteps.intValue else { return }
            BandLink.shared.onBLEQueue { self.phoneStepsLocal = max(self.phoneStepsLocal, n) }
        }
    }

    /// Asks for Motion & Fitness permission once (needed for the iPhone step count), e.g. when the alarm is set up.
    func requestMotionPermission() {
        guard CMPedometer.isStepCountingAvailable() else { return }
        pedometer.queryPedometerData(from: Date().addingTimeInterval(-60), to: Date()) { _, _ in }
    }

    /// The emergency off is locked during the first minutes of a ringing morning.
    var emergencyLocked: Bool {
        guard let unlock = emergencyUnlockAt else { return false }
        switch current {
        case .ringing, .watching: return Date() < unlock
        default: return false
        }
    }

    private static func steps(since: Date) -> Int {
        let rows = Engine.load(from: Int(since.timeIntervalSince1970), to: Int(Date().timeIntervalSince1970))
        return Engine.steps(rows[...]) ?? 0
    }

    /// Lying in bed (asleep or not) during the stay-up check: `minutes` full minutes in a row since you got up with
    /// fewer than 5 steps, almost no wrist movement in every minute, and the band reporting STILL or SLEEP for most
    /// of them. Heart rate isn't used. Sitting and moving around (eating, getting ready) moves the wrist, so it
    /// doesn't count.
    private func lyingStill(minutes: Int) -> Bool {
        let now = Int(Date().timeIntervalSince1970)
        let span = minutes * 60
        let latest = Engine.load(from: now - span - 180, to: now)
        guard let newest = latest.last, now - Int(newest.0.unix) < 150 else { return false }   // need fresh data
        let end = Int(newest.0.unix)
        let start = end - span
        guard start >= Int(upAt.timeIntervalSince1970) else { return false }                 // only time since you got up
        let rows = latest.filter { Int($0.0.unix) > start }
        guard rows.count >= span * 8 / 10 else { return false }                                // mostly complete
        if (Engine.steps(rows[...]) ?? 0) >= 5 { return false }

        var byMinute: [Int: (accel: Double, n: Int, still: Int)] = [:]
        for (h, r) in rows {
            let m = (Int(h.unix) - start - 1) / 60
            let x = byMinute[m] ?? (0, 0, 0)
            let still = r.bandState == "STILL" || r.bandState == "SLEEP" ? 1 : 0
            byMinute[m] = (x.accel + Double(r.dynamicAccelG), x.n + 1, x.still + still)
        }
        let full = byMinute.values.filter { $0.n >= 30 }
        guard full.count >= minutes else { return false }
        let limit = restAccelLimit()
        let quiet = full.allSatisfy { $0.accel / Double($0.n) <= limit }
        let stillCount = full.filter { $0.still * 2 > $0.n }.count
        return quiet && stillCount * 5 >= full.count * 4                                      // STILL/SLEEP in 4 of 5 minutes
    }

    /// "Near rest" wrist movement: a little above the typical per-minute movement while you were asleep (the 90 min
    /// before the last half hour before getting up), cached per morning. Falls back to 0.03 g without data.
    private func restAccelLimit() -> Double {
        let up = Int(upAt.timeIntervalSince1970)
        if let r = restLimit, r.key == up / 3600 { return r.accel }
        let night = Engine.load(from: up - 2 * 3600, to: up - 30 * 60)
        var byMinute: [Int: (Double, Int)] = [:]
        for (h, r) in night {
            let m = Int(h.unix) / 60
            let x = byMinute[m] ?? (0, 0)
            byMinute[m] = (x.0 + Double(r.dynamicAccelG), x.1 + 1)
        }
        let means = byMinute.values.filter { $0.1 >= 30 }.map { $0.0 / Double($0.1) }.sorted()
        var limit = 0.03
        if means.count >= 20 {
            let typical = means[means.count / 2]
            limit = max(typical * 2.5, typical + 0.01)
        }
        restLimit = (up / 3600, limit)
        return limit
    }

    private func publish(_ f: @escaping () -> Void) { DispatchQueue.main.async(execute: f) }

    // MARK: smart wake

    /// Once a minute inside [set time − window, set time): look at the last ~3 minutes of band data.
    private func smartWakeCheck(setTime at: Date, config: AlarmConfig, now: Date) {
        let windowStart = at.addingTimeInterval(-TimeInterval(config.smartWindowMin * 60))
        guard now >= windowStart, now < at, now.timeIntervalSince(lastSmartCheck) >= 60, !smartChecking else { return }
        // The band's own vibration (e.g. an extra alarm) looks like movement: ignore the 6 minutes after any band
        // alarm, and an extra alarm that's about to ring. (3 Dec 2026: the 07:30 extra alarm triggered smart wake.)
        let extraFire = ExtraAlarm.stored?.fire ?? .distantPast
        if now.timeIntervalSince(lastBandRing) < 6 * 60 || abs(now.timeIntervalSince(extraFire)) < 6 * 60 { return }
        lastSmartCheck = now
        smartChecking = true
        analysisQ.async {
            let sign = self.lightSleepSign(setTime: at)
            self.smartChecking = false
            guard let sign else { return }
            DispatchQueue.main.async { self.smartRing(setTime: at, why: sign) }
        }
    }

    /// A sign of light sleep or waking in the last ~3 minutes (an estimate from wrist data, not a sleep stage):
    /// the band not reporting SLEEP for 2 of 3 minutes, clearly more movement than usual tonight, or heart rate
    /// clearly above the night's lowest. nil = no sign, or not enough fresh data to tell.
    private func lightSleepSign(setTime: Date) -> String? {
        let now = Int(Date().timeIntervalSince1970)
        let recent = Engine.load(from: now - 180, to: now)
        guard recent.count >= 90, let newest = recent.last, now - Int(newest.0.unix) < 150 else { return nil }

        // Tonight's reference values, computed once per morning.
        let key = Int(setTime.timeIntervalSince1970)
        if nightBaseline?.key != key {
            let night = Engine.load(from: key - 8 * 3600, to: now - 180)
            guard night.count >= 1800 else { return nil }          // need at least ~30 min of tonight's data
            let hrs = Engine.perMinuteHR(night[...]).values.sorted()
            var accelByMin: [Int: (Double, Int)] = [:]
            for (h, r) in night {
                let m = Int(h.unix) / 60
                let s = accelByMin[m] ?? (0, 0)
                accelByMin[m] = (s.0 + Double(r.dynamicAccelG), s.1 + 1)
            }
            let accels = accelByMin.values.map { $0.0 / Double($0.1) }.sorted()
            nightBaseline = (key, hrs.isEmpty ? 0 : hrs[hrs.count / 20],          // ~lowest (5th percentile, ignores glitches)
                             accels.isEmpty ? 0 : accels[accels.count / 2])       // typical (median) movement
        }
        guard let base = nightBaseline else { return nil }

        struct Minute { var states: [String] = []; var accel = 0.0; var n = 0; var hr = 0.0; var hrN = 0 }
        var byMinute: [Int: Minute] = [:]
        for (h, r) in recent {
            let m = Int(h.unix) / 60
            var x = byMinute[m] ?? Minute()
            x.states.append(r.bandState)
            x.accel += Double(r.dynamicAccelG)
            x.n += 1
            if (25...230).contains(Int(r.heartRate)) { x.hr += Double(r.heartRate); x.hrN += 1 }
            byMinute[m] = x
        }
        let last = byMinute.keys.sorted().suffix(3).compactMap { byMinute[$0] }.filter { $0.n >= 20 }
        guard last.count >= 2 else { return nil }

        let notSleeping = last.filter { m in m.states.filter { $0 == "SLEEP" }.count * 2 < m.states.count }.count
        if notSleeping >= 2 { return "the band stopped reporting sleep" }
        let latest = last.suffix(2)
        let accelNow = latest.map { $0.accel / Double($0.n) }.max() ?? 0
        if accelNow > max(base.accel * 3, base.accel + 0.02) { return "you started moving" }
        let hrNow = latest.filter { $0.hrN > 0 }.map { $0.hr / Double($0.hrN) }
        if base.lowHR > 0, hrNow.count == 2, hrNow.allSatisfy({ $0 >= base.lowHR + 10 }) {
            return "your heart rate rose from the night's low"
        }
        return nil
    }

    /// Ring now, before the set time: buzz the band with the alarm pattern and treat it as the alarm having fired.
    private func smartRing(setTime at: Date, why: String) {
        guard !rehearsing, case let .waiting(w) = current, w == at else { return }
        let now = Date()
        guard now < at else { return }                        // never later than the set time: the band rings then
        let config = AlarmConfig.current
        smartFiredFor = at
        startMorning(now)
        morningFire = at
        nextBandRing = at.addingTimeInterval(Double(config.durationSeconds) + 20)   // band rings at the set time anyway
        current = .ringing(now)
        lastBuzz = now
        lastStepCheck = .distantPast
        pausedLocal = .distantPast
        smartBuzzUntil = now.addingTimeInterval(TimeInterval(config.durationSeconds))
        UserDefaults.standard.set(now, forKey: "wakeFire")
        BandLink.shared.buzz(effects: config.effects, loops: 6)
        let early = max(1, Int((at.timeIntervalSince(now) / 60).rounded()))
        BandLink.shared.noteFromGuard("smart wake: \(why) — ringing \(early) min early")
        let note = "Smart wake: \(why), so it rang \(early) min before your alarm."
        publish {
            self.phase = .ringing(now); self.stepsSinceAlarm = 0; self.pausedUntil = .distantPast; self.smartWakeNote = note
        }
        if config.phoneBackup {
            // iPhone alarms soon after the early ring AND the full set from the set time, so they never run out early.
            let fromSet = Self.offsets(config).map { $0 + Int((at.timeIntervalSince(now) / 60).rounded()) }
            let offs = Array(Set([2, 6, 10] + fromSet)).sorted()
            schedulePhoneBackups(fire: now, offsets: offs)
        }
    }

    // MARK: rehearsal

    /// Starts a practice morning: band alarm in 90 s with your pattern, then the full wake guard on a fast clock.
    /// Returns a reason when it can't start.
    func startRehearsal() -> String? {
        guard !rehearsing else { return "A rehearsal is already running." }
        guard BandLink.shared.dataChannel else { return "Connect the band first (keep it close to the phone)." }
        let config = AlarmConfig.current
        switch current {
        case .ringing, .watching:
            return "Not while a real morning is in progress."
        case let .waiting(at) where at.timeIntervalSinceNow < TimeInterval((config.smartWindowMin + 25) * 60):
            return "Your real alarm is too close — try again after it."
        default:
            break
        }
        let now = Date()
        let fire = now.addingTimeInterval(90)
        rehearsing = true
        rehearsalDeadline = now.addingTimeInterval(20 * 60)
        UserDefaults.standard.set(now, forKey: "rehearsalStart")
        deferredFire = nil
        lastBuzz = .distantPast
        lastStepCheck = .distantPast
        lastRelapseCheck = .distantPast
        pausedLocal = .distantPast
        smartBuzzUntil = .distantPast
        current = .waiting(fire)
        let hhmm = Self.hhmm.string(from: fire)
        publish {
            self.rehearsal = RehearsalReport(started: now, fire: fire)
            self.phase = .waiting(fire); self.stepsSinceAlarm = 0; self.pausedUntil = .distantPast; self.smartWakeNote = nil
            self.emergencyUnlockAt = nil
            // Follow the band's reply to the rehearsal alarm.
            self.noteWatch = BandLink.shared.$alarmNote.sink { [weak self] note in
                guard let self, var r = self.rehearsal, r.running, !r.bandArmed, r.bandRang == nil else { return }
                r.bandNote = note
                if note.contains("✓") && note.contains(hhmm) { r.bandArmed = true }
                self.rehearsal = r
            }
        }
        BandLink.shared.armBandAlarm(at: fire, config: config)
        BandLink.shared.noteFromGuard("rehearsal: band alarm armed for \(hhmm)")
        if config.phoneBackup && phoneBackupAvailable {
            schedulePhoneBackups(fire: fire, offsets: Self.rehearsalBackupOffsetsMin)
        } else {
            let why = config.phoneBackup ? "needs iOS 26" : "off in settings"
            updateReport { $0.backupsScheduled = 0; $0.backupsNote = why }
        }
        // Belt and braces: end it even if the band stops sending heartbeats.
        DispatchQueue.main.asyncAfter(deadline: .now() + 21 * 60) { [weak self] in
            guard let self, self.rehearsing, self.rehearsal?.started == now else { return }
            self.endRehearsal(outcome: "Timed out after 20 min")
        }
        return nil
    }

    func stopRehearsal() { endRehearsal(outcome: "Stopped early") }

    /// Is there a morning the emergency control can turn off (in progress, or the alarm is less than 12 h away)?
    var canTurnOffThisMorning: Bool {
        if rehearsing { return true }
        switch current {
        case .ringing, .watching: return true
        case let .waiting(at): return at.timeIntervalSinceNow < 12 * 3600
        default: return false
        }
    }

    /// Emergency off (press and hold 5 s): no more buzzing or iPhone alarms this morning — for sick days or a broken
    /// step count. If the band's alarm hasn't rung yet this morning it is turned off for today; tomorrow's is armed.
    func turnOffThisMorning() {
        if emergencyLocked { return }
        if rehearsing { endRehearsal(outcome: "Turned off with the emergency control"); return }
        let config = AlarmConfig.current
        var pendingSet: Date?                       // this morning's set time, if it's still to come
        switch current {
        case let .waiting(at) where at.timeIntervalSinceNow < 12 * 3600: pendingSet = at
        case .ringing, .watching: pendingSet = smartFiredFor.flatMap { $0 > Date() ? $0 : nil }
        default: return
        }
        cancelPhoneBackups()
        BandLink.shared.stopBuzz()
        smartFiredFor = nil
        smartBuzzUntil = .distantPast
        pausedLocal = .distantPast
        BandLink.shared.noteFromGuard("wake guard: turned off for this morning (emergency control)")
        morningDoneFor = pendingSet ?? morningFire
        nextBandRing = .distantPast
        if pendingSet == nil { BandLink.shared.disableBandAlarm() }
        if let set = pendingSet {
            skipFire = set
            BandLink.shared.disableBandAlarm()
            if let next = config.nextFire(after: set) {
                BandLink.shared.armBandAlarm(at: next, config: config)
                deferredFire = next
            }
        }
        publish { self.pausedUntil = .distantPast; self.smartWakeNote = nil }
        finish()
    }

    private func endRehearsal(outcome: String) {
        guard rehearsing else { return }
        rehearsing = false
        rehearsalDeadline = .distantFuture
        UserDefaults.standard.removeObject(forKey: "rehearsalStart")
        if isRinging { BandLink.shared.stopBuzz() }
        current = .idle
        deferredFire = nil
        pausedLocal = .distantPast
        publish { self.phase = .idle; self.pausedUntil = .distantPast; self.noteWatch = nil }
        updateReport { $0.finished = Date(); $0.outcome = outcome }
        BandLink.shared.noteFromGuard("rehearsal over (\(outcome)) — re-arming the real alarm")
        restoreRealAlarm()
    }

    /// Puts the user's real alarm back on the band and the real iPhone backups back in place.
    private func restoreRealAlarm() {
        let config = AlarmConfig.current
        BandLink.shared.forgetArmedAlarm()       // if the band is out of reach now, the next sync re-arms it
        BandLink.shared.armAlarm(force: true)
        if let fire = config.nextFire(after: Date().addingTimeInterval(60)) {
            prepare(for: fire, config: config)
        } else {
            cancelPhoneBackups()
        }
    }

    private func bandAlarmRang(at date: Date) {
        guard rehearsing else { return }
        updateReport { if $0.bandRang == nil { $0.bandRang = date } }
    }

    private func updateReport(_ change: @escaping (inout RehearsalReport) -> Void) {
        publish { if var r = self.rehearsal { change(&r); self.rehearsal = r } }
    }

    private static let hhmm: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f }()
    private static let hhmmss: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f }()

    // MARK: iPhone backup alarms (AlarmKit, iOS 26)

    var phoneBackupAvailable: Bool {
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) { return true }
        #endif
        return false
    }

    static func offsets(_ config: AlarmConfig) -> [Int] { config.antiSnooze ? backupOffsetsMin : [2] }

    func requestPhoneAlarmPermission() {
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            Task {
                let state = try? await AlarmManager.shared.requestAuthorization()
                publish { self.phoneBackupNote = state == .authorized ? "iPhone backup alarms allowed ✓" : "iPhone alarms not allowed — enable in Settings › Band Lab" }
            }
        }
        #endif
    }

    // AlarmKit work runs one job at a time, in order, so a cancel can never race a schedule and leave an
    // alarm behind that nothing knows about.
    private let backupLock = NSLock()
    private var backupWork: Task<Void, Never>?

    private func enqueueBackups(_ job: @escaping () async -> Void) {
        backupLock.lock()
        defer { backupLock.unlock() }
        let previous = backupWork
        backupWork = Task {
            await previous?.value
            await job()
        }
    }

    private func schedulePhoneBackups(fire: Date, offsets: [Int]) {
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            let forRehearsal = rehearsing
            enqueueBackups {
                let manager = AlarmManager.shared
                if manager.authorizationState == .notDetermined { _ = try? await manager.requestAuthorization() }
                guard manager.authorizationState == .authorized else {
                    self.publish { self.phoneBackupNote = "iPhone backup alarms are not allowed — tap Allow below" }
                    if forRehearsal { self.updateReport { $0.backupsScheduled = 0; $0.backupsNote = "not allowed — tap “Allow iPhone alarms”" } }
                    return
                }
                self.cancelAllPhoneAlarms()
                var ids: [String] = []
                var lastError: String?
                for minutes in offsets {
                    let at = fire.addingTimeInterval(TimeInterval(minutes * 60))
                    guard at > Date().addingTimeInterval(5) else { continue }
                    let stop = AlarmButton(text: "Stop", textColor: .white, systemImageName: "stop.circle")
                    let title: LocalizedStringResource = forRehearsal ? "Rehearsal — get up and walk" : "Get up — walk to turn the alarms off"
                    let alert = AlarmPresentation.Alert(title: title, stopButton: stop)
                    let attributes = AlarmAttributes<WakeMetadata>(presentation: AlarmPresentation(alert: alert), tintColor: .red)
                    let id = UUID()
                    let config = AlarmManager.AlarmConfiguration<WakeMetadata>.alarm(schedule: .fixed(at), attributes: attributes)
                    do {
                        _ = try await manager.schedule(id: id, configuration: config)
                        ids.append(id.uuidString)
                    } catch {
                        lastError = error.localizedDescription
                    }
                }
                self.backupIDs = ids
                // Trust what iOS actually holds, not what we asked for.
                let held = (try? manager.alarms)?.count ?? ids.count
                let n = min(ids.count, held)
                let list = "+" + offsets.map(String.init).joined(separator: ", +") + " min"
                self.publish {
                    if n == 0 {
                        self.phoneBackupNote = "⚠️ iOS didn't accept the iPhone backup alarms" + (lastError.map { " (\($0))" } ?? "")
                    } else if n < offsets.count {
                        self.phoneBackupNote = "⚠️ only \(n) of \(offsets.count) iPhone backup alarms set"
                    } else {
                        self.phoneBackupNote = "\(n) iPhone backup alarms set (\(list)) ✓"
                    }
                }
                BandLink.shared.noteFromGuard("iPhone backups: \(n) set for \(Self.hhmm.string(from: fire))" + (lastError.map { ", error: \($0)" } ?? ""))
                if forRehearsal { self.updateReport { $0.backupsScheduled = n; $0.backupsNote = list } }
            }
            return
        }
        #endif
        publish { self.phoneBackupNote = "iPhone backup alarms need iOS 26" }
    }

    private func cancelPhoneBackups() {
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            enqueueBackups { self.cancelAllPhoneAlarms() }
            return
        }
        #endif
        backupIDs = []
    }

    #if canImport(AlarmKit)
    /// Cancels every alarm this app has with the system (the app only ever sets backup alarms).
    @available(iOS 26.0, *)
    private func cancelAllPhoneAlarms() {
        let manager = AlarmManager.shared
        var ids = Set(backupIDs.compactMap(UUID.init(uuidString:)))
        if let all = try? manager.alarms { ids.formUnion(all.map(\.id)) }
        // never touch the extra (non-wake-up) alarm
        if let extra = UserDefaults.standard.string(forKey: "extraPhoneAlarmID").flatMap(UUID.init(uuidString:)) {
            ids.remove(extra)
        }
        for id in ids { try? manager.cancel(id: id) }
        backupIDs = []
    }
    #endif
}

extension WakeGuard {
    /// The iPhone alarms iOS currently holds for Band Lab, as readable times (empty when none or unavailable).
    func heldPhoneAlarms() async -> [String] {
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            guard let all = try? AlarmManager.shared.alarms else { return [] }
            let f = DateFormatter(); f.dateFormat = "EEE HH:mm"
            return all.compactMap { a -> (Date, String)? in
                if case let .fixed(d)? = a.schedule { return (d, f.string(from: d)) }
                return nil
            }.sorted { $0.0 < $1.0 }.map(\.1)
        }
        #endif
        return []
    }

    /// What the wake-up system is waiting for right now.
    var waitingFor: Date? { if case let .waiting(at) = phase { return at } else { return nil } }
}

extension WakeGuard {
    /// A plain iPhone alarm (rings like the Clock app, even on silent) for the extra alarm. Calls back with a status.
    func setExtraPhoneAlarm(at date: Date, done: @escaping (String) -> Void) {
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            Task {
                let manager = AlarmManager.shared
                if manager.authorizationState == .notDetermined { _ = try? await manager.requestAuthorization() }
                guard manager.authorizationState == .authorized else { done("⚠️ iPhone alarms not allowed"); return }
                if let old = UserDefaults.standard.string(forKey: "extraPhoneAlarmID").flatMap(UUID.init(uuidString:)) {
                    try? manager.cancel(id: old)
                }
                let stop = AlarmButton(text: "Stop", textColor: .white, systemImageName: "stop.circle")
                let alert = AlarmPresentation.Alert(title: "Band Lab alarm", stopButton: stop)
                let attributes = AlarmAttributes<WakeMetadata>(presentation: AlarmPresentation(alert: alert), tintColor: .blue)
                let id = UUID()
                // Saved before scheduling so a backup re-schedule running at the same moment never cancels it.
                UserDefaults.standard.set(id.uuidString, forKey: "extraPhoneAlarmID")
                do {
                    _ = try await manager.schedule(id: id, configuration: .alarm(schedule: .fixed(date), attributes: attributes))
                    let held = ((try? manager.alarms) ?? []).contains { $0.id == id }
                    let f = DateFormatter(); f.dateFormat = "HH:mm"
                    done(held ? "iPhone alarm set for \(f.string(from: date)) ✓" : "⚠️ iOS accepted it but doesn't list it")
                } catch {
                    done("⚠️ iOS refused the iPhone alarm (\(error.localizedDescription))")
                }
            }
            return
        }
        #endif
        done("iPhone alarms need iOS 26")
    }

    func cancelExtraPhoneAlarm() {
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            if let id = UserDefaults.standard.string(forKey: "extraPhoneAlarmID").flatMap(UUID.init(uuidString:)) {
                try? AlarmManager.shared.cancel(id: id)
            }
        }
        #endif
        UserDefaults.standard.removeObject(forKey: "extraPhoneAlarmID")
    }
}
