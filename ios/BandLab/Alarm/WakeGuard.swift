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
///  3. Anti-snooze: after the alarm, the app keeps re-buzzing the band every minute until you've walked
///     `stepsToDismiss` steps (counted by the band) or solved the wake-up check in the app.
final class WakeGuard: ObservableObject {
    static let shared = WakeGuard()

    enum Phase: Equatable { case idle, waiting(Date), ringing(Date), up }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var stepsSinceAlarm = 0
    @Published private(set) var phoneBackupNote = ""

    private static let backupOffsetsMin = [2, 6, 10, 15, 20, 30]
    private var lastBuzz = Date.distantPast
    private var lastStepCheck = Date.distantPast

    init() {
        // Survive app relaunches (iOS restores the app in the background for Bluetooth events).
        if let fire = UserDefaults.standard.object(forKey: "wakeFire") as? Date, Date().timeIntervalSince(fire) < 45 * 60 {
            phase = Date() >= fire ? .ringing(fire) : .waiting(fire)
        }
    }

    var ringing: Bool { if case .ringing = phase { return true } else { return false } }

    /// The wake guard is "hot" from the alarm time until you're up (or 45 min have passed).
    var active: Bool {
        if case let .ringing(since) = phase { return Date().timeIntervalSince(since) < 45 * 60 }
        if case let .waiting(at) = phase { return Date() >= at }
        return false
    }

    private var backupIDs: [String] {
        get { UserDefaults.standard.stringArray(forKey: "backupAlarmIDs") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "backupAlarmIDs") }
    }

    // MARK: arming

    /// Called whenever the alarm is (re)armed on the band.
    func prepare(for fire: Date, config: AlarmConfig) {
        publish { self.phase = .waiting(fire); self.stepsSinceAlarm = 0 }
        UserDefaults.standard.set(fire, forKey: "wakeFire")
        if config.phoneBackup { schedulePhoneBackups(fire: fire, antiSnooze: config.antiSnooze) } else { cancelPhoneBackups() }
    }

    func disarm() {
        cancelPhoneBackups()
        publish { self.phase = .idle }
    }

    /// You're up: stop everything for today.
    func confirmUp(reason: String) {
        cancelPhoneBackups()
        BandLink.shared.stopVibration()
        publish { self.phase = .up }
        BandLink.shared.noteFromGuard("wake guard: up (\(reason))")
    }

    // MARK: running (called from the Bluetooth heartbeat, also in the background)

    func tick(link: BandLink) {
        let now = Date()
        let config = AlarmConfig.current
        switch phase {
        case let .waiting(at) where now >= at:
            publish { self.phase = .ringing(at) }
        case let .ringing(since):
            guard config.antiSnooze else { return }
            if now.timeIntervalSince(since) > 45 * 60 { publish { self.phase = .idle }; return }
            // re-buzz the band every 75 s (the band's own alarm covers the first ring)
            if now.timeIntervalSince(since) > Double(config.durationSeconds) + 15, now.timeIntervalSince(lastBuzz) > 75 {
                lastBuzz = now
                link.ringPattern(config)
            }
            if now.timeIntervalSince(lastStepCheck) > 30 {
                lastStepCheck = now
                let steps = Self.steps(since: since)
                publish { self.stepsSinceAlarm = steps }
                if steps >= config.stepsToDismiss { confirmUp(reason: "\(steps) steps") }
            }
        default:
            break
        }
    }

    private static func steps(since: Date) -> Int {
        let rows = Engine.load(from: Int(since.timeIntervalSince1970), to: Int(Date().timeIntervalSince1970))
        return Engine.steps(rows[...]) ?? 0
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
