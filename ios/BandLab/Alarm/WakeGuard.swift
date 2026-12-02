import Foundation
import SwiftUI
import Whoop5Protocol
#if canImport(AlarmKit)
import AlarmKit

@available(iOS 26.0, *)
struct WakeMetadata: AlarmMetadata {}
#endif

/// Makes sure you actually get up. Three independent layers, so one failing never means oversleeping:
///  1. The band's own alarm rings at the set time — stored on the band, works with the phone off or far away.
///  2. iPhone system alarms (AlarmKit) at +2, +6, +10, +15, +20 and +30 min — ring like the Clock app, even on
///     silent or Focus. Each one only rings if you haven't proven you're up yet.
///  3. Anti-snooze: after the alarm, the app keeps re-buzzing the band every ~75 s until you've walked
///     `stepsToDismiss` steps (counted by the band) or solved the wake-up check. A double-tap on the band
///     pauses it for one minute.
///  4. Fall-back-asleep watch: for `watchMinutes` after you're up, lying back down still (band sleep state,
///     no steps, heart rate back near resting) starts everything again.
final class WakeGuard: ObservableObject {
    static let shared = WakeGuard()

    enum Phase: Equatable {
        case idle
        case waiting(Date)                         // alarm armed for this time
        case ringing(Date)                         // ringing since (steps are counted from here)
        case watching(until: Date)                 // up — watching for falling back asleep until this time
        case up
    }

    /// UI copy of `current` (published on the main thread); the logic runs on the Bluetooth queue.
    @Published private(set) var phase: Phase = .idle
    private var current: Phase = .idle
    @Published private(set) var stepsSinceAlarm = 0
    @Published private(set) var phoneBackupNote = ""
    @Published private(set) var pausedUntil = Date.distantPast

    private static let backupOffsetsMin = [2, 6, 10, 15, 20, 30]
    private var lastBuzz = Date.distantPast
    private var lastStepCheck = Date.distantPast
    private var lastRelapseCheck = Date.distantPast
    private var deferredFire: Date?               // next day's alarm, armed once this morning is over

    init() {
        // Survive app relaunches (iOS restores the app in the background for Bluetooth events).
        if let fire = UserDefaults.standard.object(forKey: "wakeFire") as? Date, Date().timeIntervalSince(fire) < 45 * 60 {
            current = Date() >= fire ? .ringing(fire) : .waiting(fire)
            phase = current
        }
    }

    var ringing: Bool { if case .ringing = current { return true } else { return false } }

    var watching: Bool { if case .watching = current { return true } else { return false } }

    /// "Hot" from the alarm time until the morning is over: syncs every minute meanwhile.
    var active: Bool {
        switch current {
        case let .ringing(since): return Date().timeIntervalSince(since) < 45 * 60
        case let .waiting(at): return Date() >= at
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
        if ringing || watching { deferredFire = fire; return }
        current = .waiting(fire)
        publish { self.phase = .waiting(fire); self.stepsSinceAlarm = 0 }
        UserDefaults.standard.set(fire, forKey: "wakeFire")
        if config.phoneBackup { schedulePhoneBackups(fire: fire, antiSnooze: config.antiSnooze) } else { cancelPhoneBackups() }
    }

    func disarm() {
        cancelPhoneBackups()
        deferredFire = nil
        current = .idle
        publish { self.phase = .idle }
    }

    /// Steps reached or wake-up check solved.
    func confirmUp(reason: String) {
        cancelPhoneBackups()
        BandLink.shared.stopBuzz()
        let config = AlarmConfig.current
        BandLink.shared.noteFromGuard("wake guard: up (\(reason))")
        if config.antiSnooze && config.relapseWatch {
            let until = Date().addingTimeInterval(TimeInterval(config.watchMinutes * 60))
            current = .watching(until: until)
            publish { self.phase = .watching(until: until) }
        } else {
            finish()
        }
    }

    /// The morning is over: arm tomorrow.
    private func finish() {
        current = .up
        publish { self.phase = .up }
        UserDefaults.standard.removeObject(forKey: "wakeFire")
        if let next = deferredFire {
            deferredFire = nil
            prepare(for: next, config: AlarmConfig.current)
        }
    }

    /// Double-tap on the band while it's ringing: quiet for one minute. It comes back until you're up.
    func doubleTap() {
        guard ringing else { return }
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
        switch current {
        case let .waiting(at) where now >= at:
            current = .ringing(at)
            publish { self.phase = .ringing(at) }
        case let .ringing(since):
            if now.timeIntervalSince(since) > 45 * 60 { finish(); return }
            guard config.antiSnooze else {
                if now.timeIntervalSince(since) > Double(config.durationSeconds) + 60 { finish() }
                return
            }
            // re-buzz every 75 s after the band's own alarm, unless paused by a double-tap
            if now > pausedLocal, now.timeIntervalSince(since) > Double(config.durationSeconds) + 15,
               now.timeIntervalSince(lastBuzz) > 75 {
                lastBuzz = now
                link.ringPattern(config)
            }
            if now.timeIntervalSince(lastStepCheck) > 30 {
                lastStepCheck = now
                let steps = Self.steps(since: since)
                publish { self.stepsSinceAlarm = steps }
                if steps >= config.stepsToDismiss { confirmUp(reason: "\(steps) steps") }
            }
        case let .watching(until):
            if now > until { finish(); return }
            if now.timeIntervalSince(lastRelapseCheck) > 60 {
                lastRelapseCheck = now
                if Self.fellBackAsleep() {
                    link.noteFromGuard("wake guard: back in bed — ringing again")
                    current = .ringing(now)
                    lastBuzz = now
                    lastStepCheck = Date.distantPast
                    publish { self.phase = .ringing(now); self.stepsSinceAlarm = 0 }
                    link.ringPattern(config)
                    if config.phoneBackup { schedulePhoneBackups(fire: now.addingTimeInterval(-60), antiSnooze: true) }
                }
            }
        default:
            break
        }
    }

    private static func steps(since: Date) -> Int {
        let rows = Engine.load(from: Int(since.timeIntervalSince1970), to: Int(Date().timeIntervalSince1970))
        return Engine.steps(rows[...]) ?? 0
    }

    /// Lying back down: in the last 4 minutes no walking, and the band reports sleep for 2+ minutes, or
    /// you've been completely still for all 4 with your heart rate back near last night's resting rate.
    private static func fellBackAsleep() -> Bool {
        let now = Int(Date().timeIntervalSince1970)
        let rows = Engine.load(from: now - 240, to: now)
        guard rows.count >= 120, let newest = rows.last, now - Int(newest.0.unix) < 180 else { return false }
        if (Engine.steps(rows[...]) ?? 0) >= 5 { return false }
        var byMinute: [Int: [String]] = [:]
        for r in rows { byMinute[Int(r.0.unix) / 60, default: []].append(r.1.bandState) }
        func majority(_ s: [String], _ states: Set<String>) -> Bool { s.filter(states.contains).count * 2 > s.count }
        let sleepMin = byMinute.values.filter { majority($0, ["SLEEP"]) }.count
        let stillMin = byMinute.values.filter { majority($0, ["SLEEP", "STILL"]) }.count
        let hrs = rows.map { Double($0.1.heartRate) }.filter { (25...230).contains($0) }
        let hr = hrs.isEmpty ? 999 : hrs.reduce(0, +) / Double(hrs.count)
        let rhr = Engine.shared.nights.last?.rhr ?? 55
        return sleepMin >= 2 || (stillMin >= 4 && hr < rhr + 8)
    }

    private func publish(_ f: @escaping () -> Void) { DispatchQueue.main.async(execute: f) }

    // MARK: iPhone backup alarms (AlarmKit, iOS 26)

    var phoneBackupAvailable: Bool {
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) { return true }
        #endif
        return false
    }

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

    private func schedulePhoneBackups(fire: Date, antiSnooze: Bool) {
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            Task {
                let manager = AlarmManager.shared
                if manager.authorizationState == .notDetermined { _ = try? await manager.requestAuthorization() }
                guard manager.authorizationState == .authorized else {
                    publish { self.phoneBackupNote = "iPhone backup alarms are not allowed — tap Allow below" }
                    return
                }
                cancelPhoneBackups()
                var ids: [String] = []
                let offsets = antiSnooze ? Self.backupOffsetsMin : [2]
                for minutes in offsets {
                    let stop = AlarmButton(text: "Stop", textColor: .white, systemImageName: "stop.circle")
                    let alert = AlarmPresentation.Alert(title: "Get up — walk to turn the alarms off", stopButton: stop)
                    let attributes = AlarmAttributes<WakeMetadata>(presentation: AlarmPresentation(alert: alert), tintColor: .red)
                    let id = UUID()
                    let config = AlarmManager.AlarmConfiguration<WakeMetadata>.alarm(
                        schedule: .fixed(fire.addingTimeInterval(TimeInterval(minutes * 60))), attributes: attributes)
                    if (try? await manager.schedule(id: id, configuration: config)) != nil { ids.append(id.uuidString) }
                }
                backupIDs = ids
                let n = ids.count
                publish { self.phoneBackupNote = "\(n) iPhone backup alarm\(n == 1 ? "" : "s") set (+" + offsets.map(String.init).joined(separator: ", +") + " min) ✓" }
            }
            return
        }
        #endif
        publish { self.phoneBackupNote = "iPhone backup alarms need iOS 26" }
    }

    private func cancelPhoneBackups() {
        #if canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            for s in backupIDs { if let id = UUID(uuidString: s) { try? AlarmManager.shared.cancel(id: id) } }
        }
        #endif
        backupIDs = []
    }
}
