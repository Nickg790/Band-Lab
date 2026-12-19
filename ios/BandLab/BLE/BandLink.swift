import CoreBluetooth
import Foundation
import Whoop5Protocol

extension Notification.Name {
    static let bandSynced = Notification.Name("bandSynced")
    /// Posted about every 10 s from the Bluetooth heartbeat — also while the app is in the background, as long as
    /// the band is connected. Feature code that must run overnight/in the background hooks in here.
    /// Posted on the Bluetooth queue (not the main thread).
    static let bandTick = Notification.Name("bandTick")
    /// A live band event (object: BandEvent). Only events happening now, not ones replayed from stored history.
    static let bandEvent = Notification.Name("bandEvent")
}

/// A band event as it happens (e.g. 14 = DOUBLE_TAP, 57 = alarm rang, 3 = battery level).
struct BandEvent {
    let number: UInt8
    let name: String
    let date: Date
}

/// Everything Bluetooth: finding the band, bonding, overnight history sync, live heart rate.
///
/// Two channels:
/// - the band's own encrypted data channel (history, live HR + R-R, skin temp, SpO2, motion) — needs a bond and,
///   on firmware 50.43.x, a valid WHOOP token on the band;
/// - the standard Bluetooth heart-rate service (HR + R-R) — always works, no bond. It also acts as the app's
///   heartbeat: each notification wakes the app in the background, which is when periodic syncs are started.
///
/// Only read commands are ever sent (allow-list below). History chunks are written to disk before they are
/// acknowledged, so a dropped link never loses data.
final class BandLink: NSObject, ObservableObject {
    static let shared = BandLink()

    enum Status: String {
        case bluetoothOff = "Bluetooth off", searching = "Looking for band", connecting = "Connecting",
             bonding = "Pairing", connected = "Connected", syncing = "Syncing"
    }

    @Published private(set) var status: Status = .searching
    @Published private(set) var liveHR: Int?
    @Published private(set) var liveRR: [Int] = []
    @Published private(set) var liveRMSSD: Double?
    @Published private(set) var battery: Int?
    @Published private(set) var lastSync: Date? = UserDefaults.standard.object(forKey: "lastSync") as? Date
    @Published private(set) var syncNote = ""
    @Published private(set) var dataChannel = false
    @Published private(set) var historyLocked = UserDefaults.standard.bool(forKey: "historyLocked")
    @Published private(set) var log: [String] = []
    @Published private(set) var alarmNote = ""
    /// Status of the extra (non-wake-up) alarm in band slot 2.
    @Published private(set) var extraAlarmNote = ""

    static let whoopService = CBUUID(string: "FD4B0001-CCE1-4033-93CE-002D5875F58A")
    static let toBandChar = CBUUID(string: "FD4B0002-CCE1-4033-93CE-002D5875F58A")
    static let notifyChars = [CBUUID(string: "FD4B0003-CCE1-4033-93CE-002D5875F58A"),
                              CBUUID(string: "FD4B0004-CCE1-4033-93CE-002D5875F58A"),
                              CBUUID(string: "FD4B0005-CCE1-4033-93CE-002D5875F58A")]
    static let hrService = CBUUID(string: "180D")
    static let hrMeasurement = CBUUID(string: "2A37")
    static let batteryService = CBUUID(string: "180F")
    static let batteryLevel = CBUUID(string: "2A19")

    private enum Cmd: UInt8 {
        case toggleRealtimeHR = 3, abortHistory = 20, sendHistory = 22, historyResult = 23, getDataRange = 34,
             setAlarm = 66, getAlarm = 67, runAlarm = 68, disableAlarm = 69, runHaptics = 79, stopHaptics = 122,
             getHello = 145, getClock = 147, setClock = 146, setClockOld = 10
    }

    private let q = DispatchQueue(label: "bandlab.ble")
    private var central: CBCentralManager!
    private var band: CBPeripheral?
    private var toBand: CBCharacteristic?
    private var reassemblers: [CBUUID: Whoop5Reassembler] = [:]
    private var notifying = Set<CBUUID>()
    private var seq: UInt8 = 0
    private var pending: [(layout: UInt8, unix: UInt32, subsec: UInt16, raw: [UInt8])] = []
    private var syncing = false
    private var syncStarted = Date.distantPast
    private var lastHistoryFrame = Date.distantPast
    private var recordsThisSync = 0
    private var lastSyncAttempt = Date.distantPast
    private var bondAttempts = 0
    private var liveWanted = false
    private var rrWindow: [Int] = []
    private var lastLiveSaved = 0
    private var pendingAlarm: (fire: Date, pattern: [UInt8], extra: Bool)?
    private var readbackRetried = false
    private var lockLogged: Date?
    private static let hhmmFormat: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f }()
    private var verifying = false                  // the next alarm read-back comes from the watchdog
    private var nextAlarmCheck = Date.distantPast
    /// The alarm the band should be holding right now (survives app restarts), checked by the watchdog.
    private var bandShould: BandAlarmState? {
        get { UserDefaults.standard.data(forKey: "bandShouldHold").flatMap { try? JSONDecoder().decode(BandAlarmState.self, from: $0) } }
        set { UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "bandShouldHold") }
    }
    /// When the watchdog last found the band without its alarm and put it back (shown on the Alarm screen).
    @Published private(set) var lastAutoRearm: Date? = UserDefaults.standard.object(forKey: "lastAutoRearm") as? Date
    /// The wake-up alarm the wake guard and iPhone backups were last prepared for.
    private var preparedKey: String { get { UserDefaults.standard.string(forKey: "preparedKey") ?? "" }
                                      set { UserDefaults.standard.set(newValue, forKey: "preparedKey") } }
    /// Band clock minus phone clock, in seconds (band time = phone time + offset).
    private(set) var clockOffset = 0
    @Published private(set) var clockOffsetShown: Int?
    @Published private(set) var clockNote = ""
    /// Reading stored data off the band again (More › Missing nights).
    @Published private(set) var rereading = false
    @Published private(set) var rereadNote = ""
    private var reread: Reread?
    private var lastRange: DataRange?              // from the sync in progress
    private var clockReplied = false
    private var newestRecord = UserDefaults.standard.integer(forKey: "lastBandRecord")
    private var clockTries = 0
    private var clockRound = 0
    private var nextClockCheck = Date.distantFuture
    /// Heart rate has been coming in without a break since then (= the band is worn).
    private var wornSince = Date.distantFuture
    private var lastWorn = Date.distantPast
    /// The band is worn and synced, but isn't saving anything to its memory.
    @Published private(set) var notRecording = false
    private var lastTickPost = Date.distantPast
    private var armedKey: String { get { UserDefaults.standard.string(forKey: "armedKey") ?? "" }
                                   set { UserDefaults.standard.set(newValue, forKey: "armedKey") } }

    private var savedBandID: UUID? {
        get { UserDefaults.standard.string(forKey: "bandID").flatMap(UUID.init(uuidString:)) }
        set { UserDefaults.standard.set(newValue?.uuidString, forKey: "bandID") }
    }

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: q, options: [
            CBCentralManagerOptionRestoreIdentifierKey: "bandlab.central",
            CBCentralManagerOptionShowPowerAlertKey: true,
        ])
    }

    // MARK: public actions (any thread)

    func syncNow() { q.async { self.startSync(force: true) } }

    func setLive(_ on: Bool) {
        q.async {
            self.liveWanted = on
            if self.dataChannel { self.send(.toggleRealtimeHR, [on ? 1 : 0]) }
        }
    }

    // MARK: alarm
    //
    // Formats from OpenHoop (docs/provenance.md, packages/protocol/src/requests.ts), checked against the official app:
    //   SET_ALARM_TIME  [04][slot][u32 band unix s][u16 1/32768 s][8 effects][u16 effect loops][u8 pattern loops]
    //                   [u8 seconds][u8 alarm type 0]   (21 bytes, at least 60 s in the future)
    //   RUN_ALARM [02][slot]   DISABLE_ALARM [02][slot | FF]   GET_ALARM_TIME [04][slot]
    //   RUN_HAPTICS [01][8 effects][00 00][loops 1-6]          STOP_HAPTICS [01]
    //   replies carry [04][status]..: 1 = valid pattern, 5 = played, 10 = invalid alarm time, ...

    private static let alarmSlot: UInt8 = 1
    private static let alarmStatus = ["unknown", "accepted", "invalid vibration effect", "invalid loop count",
                                      "invalid duration", "played", "haptics failure", "haptics timeout", "haptics busy",
                                      "stopped", "invalid alarm time", "invalid alarm slot"]

    /// Arms the band for the next occurrence of the saved alarm (or turns it off).
    func armAlarm(force: Bool = false) { q.async { self.applyAlarm(AlarmConfig.current, force: force) } }

    /// Plays this vibration pattern on the band right now.
    func testAlarm(_ a: AlarmConfig) {
        q.async {
            guard self.dataChannel else { self.publish { self.alarmNote = "Band not connected" }; return }
            self.send(.runHaptics, [1] + a.effects + [0, 0, 6])
            self.publish { self.alarmNote = "Playing a short sample (6 repeats) on the band…" }
        }
    }

    /// Rings the full alarm now (arms it 5 min ahead with this pattern, then RUN_ALARM), then re-arms the real one.
    func testFullAlarm(_ a: AlarmConfig) {
        q.async {
            guard self.dataChannel else { self.publish { self.alarmNote = "Band not connected" }; return }
            self.setAlarm(at: Date().addingTimeInterval(300), config: a)
            self.q.asyncAfter(deadline: .now() + 1.5) { self.bandShould = nil; self.send(.runAlarm, [2, Self.alarmSlot]) }
            self.q.asyncAfter(deadline: .now() + Double(a.durationSeconds) + 6) {
                self.applyAlarm(AlarmConfig.current, force: true)
            }
        }
    }

    /// Re-buzz used by the wake guard (short burst of the chosen pattern).
    func ringPattern(_ a: AlarmConfig) {
        q.async { if self.dataChannel { self.send(.runHaptics, [1] + a.effects + [0, 0, 6]) } }
    }

    func noteFromGuard(_ s: String) { q.async { self.note(s) } }

    /// Run a block on the Bluetooth queue (where the wake guard's state lives).
    func onBLEQueue(_ block: @escaping () -> Void) { q.async(execute: block) }

    /// Vibrate the band now with up to 8 waveform effects (buzz 47-50, alerts 15/16; a byte with the top bit set is a
    /// pause of (value & 0x7F) × 10 ms), repeated `loops` times (1-6). Safe to call from any thread.
    func buzz(effects: [UInt8], loops: UInt8 = 1) {
        let e = Array((effects + [UInt8](repeating: 0, count: 8)).prefix(8))
        q.async { if self.dataChannel { self.send(.runHaptics, [1] + e + [0, 0, max(1, min(6, loops))]) } }
    }

    /// Arm the band's alarm slot for `date` with `config`'s pattern (≥ 60 s ahead) — e.g. for rehearsals.
    /// If an extra alarm comes first, the band keeps that one and this one goes on right after it rings.
    func armBandAlarm(at date: Date, config: AlarmConfig) {
        q.async {
            if let x = ExtraAlarm.pending, x.fire < date, Self.extraFits(x, before: date) {
                self.armExtraOnBand(x, force: true)
            } else {
                self.setAlarm(at: date, config: config)
            }
        }
    }

    /// Ring the armed band alarm right now (RUN_ALARM).
    func ringBandAlarmNow() { q.async { self.bandShould = nil; self.send(.runAlarm, [2, Self.alarmSlot]) } }

    /// Turn the band's alarm off without changing the saved settings — e.g. smart wake already got you up, so the
    /// alarm at the set time must not ring again today. A pending extra alarm stays on the band.
    func disableBandAlarm() {
        q.async {
            if let x = ExtraAlarm.pending { self.armExtraOnBand(x, force: true); return }
            self.send(.disableAlarm, [2, 0xFF])
            self.armedKey = ""
            self.bandShould = nil
        }
    }

    /// Forget which alarm was last armed, so the next sync re-arms the saved alarm even if nothing changed
    /// (used after a rehearsal borrowed the band's alarm slot).
    func forgetArmedAlarm() { q.async { self.armedKey = "" } }

    /// Ask for fresh history now (respects an in-progress sync).
    func requestSync() { q.async { self.startSync(force: true) } }

    /// Stop the band vibrating right now (no re-arming: used while a morning is in progress).
    func stopBuzz() { q.async { if self.dataChannel { self.send(.stopHaptics, [1]) } } }

    func stopVibration() {
        q.async {
            self.send(.stopHaptics, [1])
            self.q.asyncAfter(deadline: .now() + 1) { self.applyAlarm(AlarmConfig.current, force: true) }
        }
    }

    // ONE ALARM ON THE BAND AT A TIME. The band keeps a single alarm: writing any alarm replaces the one it held,
    // whatever slot number is used (a reconnect that re-sent the wake-up alarm wiped a pending extra alarm). So the
    // app keeps both alarms itself and always puts the
    // SOONEST one on the band; when it has rung, the next one goes straight back on.

    /// An extra alarm can go on the band first only if there's time to put the wake-up alarm back after it rings.
    private static func extraFits(_ x: ExtraAlarm, before wake: Date?) -> Bool {
        guard let wake else { return true }
        return x.fire.addingTimeInterval(Double(x.seconds) + 180) < wake
    }

    private func applyAlarm(_ a: AlarmConfig, force: Bool) {
        guard dataChannel else {
            publish {
                self.alarmNote = "Will be set on the band when it connects"
                if ExtraAlarm.pending != nil { self.extraAlarmNote = "Will be set on the band when it connects" }
            }
            return
        }
        // LOCK while you're being woken: the wake guard owns the band (it keeps putting the alarm on again).
        if WakeGuard.shared.ringing && !WakeGuard.shared.isRehearsing {
            if lockLogged != .distantPast { lockLogged = .distantPast; note("alarm: waking you up — the wake guard has the band") }
            return
        }
        // LOCK for the extra alarm: from 1 minute before it until it has finished ringing, leave the band alone.
        if let x = ExtraAlarm.stored, armedKey.hasPrefix("x\(Int(x.fire.timeIntervalSince1970))-"),
           x.fire.timeIntervalSinceNow <= 62, x.fire.timeIntervalSinceNow > -(Double(x.seconds) + 15) {
            note("extra alarm \(Self.dayTime.string(from: x.fire)) is imminent or ringing — not touching it")
            return
        }
        // LOCK: from 10 minutes before the wake-up alarm until its morning is over (45 min after), nothing may re-arm
        // or move it (a sync just before the alarm must not roll it over to tomorrow).
        // Exception: if the band doesn't hold it (an extra alarm was on the band and has just rung) and there's
        // still time, it goes straight back on.
        if let current = a.nextFire(after: Date().addingTimeInterval(-45 * 60)),
           current.timeIntervalSinceNow < 10 * 60, current.timeIntervalSinceNow > -45 * 60 {
            let onBand = armedKey.hasPrefix("w\(Int(current.timeIntervalSince1970))-")
            if onBand || current.timeIntervalSinceNow < 62 {
                // Log once per morning, not on every sync.
                if lockLogged != current {
                    lockLogged = current
                    let until = Self.hhmmFormat.string(from: current.addingTimeInterval(45 * 60))
                    note(current > Date()
                         ? "alarm: \(Self.dayTime.string(from: current)) is on the band and about to ring — leaving it alone"
                         : "alarm: \(Self.dayTime.string(from: current)) morning in progress — tomorrow's alarm goes on at \(until)")
                }
                return
            }
            note("alarm: \(Self.dayTime.string(from: current)) is not on the band — putting it back now")
        }
        let wake = a.nextFire(after: Date().addingTimeInterval(60))
        var extra = ExtraAlarm.pending
        if let x = extra, !Self.extraFits(x, before: wake) {
            extra = nil
            publish { self.extraAlarmNote = "Too close to your wake-up alarm — the band keeps the wake-up alarm. The iPhone alarm still rings." }
        }

        if let x = extra {
            armExtraOnBand(x, force: force)
        } else if let fire = wake {
            let key = "w\(Int(fire.timeIntervalSince1970))-\(a.alarmPattern())-\(a.antiSnooze)-\(a.phoneBackup)"
            if force || key != armedKey {
                armedKey = key
                setAlarm(at: fire, config: a)
                let when = Self.dayTime.string(from: fire)
                publish { self.alarmNote = "Setting the band alarm for \(when)…" }
            }
        } else if force || !armedKey.isEmpty {
            send(.disableAlarm, [2, 0xFF])
            armedKey = ""
            bandShould = nil
        }

        // The wake guard and the iPhone backups follow the wake-up alarm only.
        if let fire = wake {
            let wakeKey = "\(Int(fire.timeIntervalSince1970))-\(a.alarmPattern())-\(a.antiSnooze)-\(a.phoneBackup)"
            if force || wakeKey != preparedKey {
                preparedKey = wakeKey
                WakeGuard.shared.prepare(for: fire, config: a)
            }
            if extra != nil {
                let when = Self.dayTime.string(from: fire)
                publish { self.alarmNote = "Wake-up alarm \(when): goes on the band right after the extra alarm rings (keep your phone near the band). iPhone backups are set." }
            }
        } else {
            if !preparedKey.isEmpty || force { WakeGuard.shared.disarm() }
            preparedKey = ""
            publish { self.alarmNote = "Alarm off" }
        }
    }

    private func armExtraOnBand(_ x: ExtraAlarm, force: Bool) {
        let key = "x\(Int(x.fire.timeIntervalSince1970))-\(x.effects)-\(x.seconds)"
        guard force || key != armedKey else { return }
        armedKey = key
        setAlarm(at: x.fire, pattern: x.pattern, extra: true)
        let when = Self.dayTime.string(from: x.fire)
        publish { self.extraAlarmNote = "Setting the band for \(when)…" }
    }

    private func setAlarm(at fire: Date, config a: AlarmConfig, loops: UInt8? = nil) {
        setAlarm(at: fire, pattern: a.alarmPattern(loops: loops), extra: false)
    }

    private func setAlarm(at fire: Date, pattern: [UInt8], extra: Bool) {
        pendingAlarm = (fire, pattern, extra)
        bandShould = BandAlarmState(fire: fire, pattern: pattern, extra: extra)
        readbackRetried = false
        verifying = false
        let t = UInt32(Int(fire.timeIntervalSince1970) + clockOffset)
        let time: [UInt8] = [UInt8(t & 0xFF), UInt8(t >> 8 & 0xFF), UInt8(t >> 16 & 0xFF), UInt8(t >> 24)]
        send(.setAlarm, [4, Self.alarmSlot] + time + [0, 0] + pattern + [0])
        q.asyncAfter(deadline: .now() + 1) { self.send(.getAlarm, [4, Self.alarmSlot]) }   // read it back
    }

    private func alarmReply(_ c: CommandResponse) {
        let hex = c.body.map { String(format: "%02x", $0) }.joined()
        note("band cmd \(c.command) result \(c.result) body \(hex)")
        let status = c.body.count >= 2 ? Int(c.body[1]) : 0
        let statusName = status < Self.alarmStatus.count ? Self.alarmStatus[status] : "code \(status)"
        switch c.command {
        case Cmd.setAlarm.rawValue where c.result != 2:
            guard let p = pendingAlarm else { return }
            let when = Self.dayTime.string(from: p.fire)
            pendingAlarm = nil
            if c.result == 1 && status <= 1 {
                if p.extra { publish { self.extraAlarmNote = "Set on the band for \(when) ✓" } }
                else { publish { self.alarmNote = "Set on the band for \(when) ✓" } }
            } else if !p.extra && status == 3 && p.pattern.count >= 11 && p.pattern[10] != 7 {
                // The band refused the repeat count: fall back to the official app's 7 repeats.
                setAlarm(at: p.fire, config: AlarmConfig.current, loops: 7)
            } else {
                armedKey = ""
                if p.extra { publish { self.extraAlarmNote = "The band refused it (\(statusName))" } }
                else { publish { self.alarmNote = "The band refused the alarm (\(statusName)). Try another pattern." } }
            }
        case Cmd.getAlarm.rawValue where c.result == 1 && c.body.count >= 6 && c.body[0] == 4:
            // Reply: [04][slot][u32 alarm time]… The band holds one alarm; check it is the one we last put on.
            let t = Int(UInt32(c.body[2]) | UInt32(c.body[3]) << 8 | UInt32(c.body[4]) << 16 | UInt32(c.body[5]) << 24)
            let at = Date(timeIntervalSince1970: TimeInterval(t - clockOffset))
            let when = Self.dayTime.string(from: at)
            let armed = t > 0 && at > Date()
            let fromWatchdog = verifying
            verifying = false
            guard let expected = bandShould, expected.fire > Date() else {
                if !fromWatchdog { publish { self.alarmNote = armed ? "Armed on the band for \(when) ✓" : "The band reports no upcoming alarm" } }
                return
            }
            if armed && abs(at.timeIntervalSince(expected.fire)) < 5 {
                if expected.extra { publish { self.extraAlarmNote = "Band armed for \(when) ✓" } }
                else { publish { self.alarmNote = "Armed on the band for \(when) ✓" } }
                if fromWatchdog { note("alarm check: band holds \(when) ✓") }
            } else if !readbackRetried && expected.fire.timeIntervalSinceNow > 65 {
                // The band doesn't hold what it should: put the same alarm back (once per check).
                let should = Self.dayTime.string(from: expected.fire)
                note("alarm check: band holds \(armed ? when : "nothing"), should hold \(should) — setting it again")
                setAlarm(at: expected.fire, pattern: expected.pattern, extra: expected.extra)
                readbackRetried = true
                if fromWatchdog {
                    let now = Date()
                    UserDefaults.standard.set(now, forKey: "lastAutoRearm")
                    publish {
                        self.lastAutoRearm = now
                        if expected.extra { self.extraAlarmNote = "The band had lost it — re-armed for \(should)…" }
                        else { self.alarmNote = "The band had lost the alarm — re-armed for \(should)…" }
                    }
                }
            } else {
                let msg = armed ? "⚠️ The band holds \(when), not \(Self.dayTime.string(from: expected.fire))"
                                : "⚠️ The band reports no upcoming alarm"
                if expected.extra { publish { self.extraAlarmNote = msg } } else { publish { self.alarmNote = msg } }
            }
        case Cmd.runHaptics.rawValue, Cmd.runAlarm.rawValue:
            if c.result != 1 && c.result != 2 {
                publish { self.alarmNote = "The band didn't play it (\(statusName))." }
            } else if status == 5 || status == 1 {
                publish { self.alarmNote = "Played ✓" }
            }
        case Cmd.getClock.rawValue where c.result == 1 && c.body.count >= 5:
            let band = Int(UInt32(c.body[1]) | UInt32(c.body[2]) << 8 | UInt32(c.body[3]) << 16 | UInt32(c.body[4]) << 24)
            clockOffset = band - Int(Date().timeIntervalSince1970)
            let off = clockOffset
            publish { self.clockOffsetShown = off }
            note("band clock offset \(clockOffset) s")
            clockAnswer(off: off)
        case Cmd.getClock.rawValue where c.result != 2:
            clockAnswer(off: nil)
        case Cmd.setClock.rawValue, Cmd.setClockOld.rawValue:
            note("band clock set: reply \(c.result)")
        default:
            break
        }
    }

    // MARK: extra alarm (a one-off alarm next to the wake-up alarm; the band holds whichever comes first)

    /// A plain one-off alarm: rings on the band at `date` with these effects for `seconds`. Saved, so reconnects and
    /// syncs keep it on the band instead of replacing it with the wake-up alarm.
    func setExtraAlarm(at date: Date, effects: [UInt8], seconds: Int) {
        q.async {
            ExtraAlarm(fire: date, effects: Array((effects + [UInt8](repeating: 0, count: 8)).prefix(8)),
                       seconds: max(5, min(250, seconds))).save()
            self.applyAlarm(AlarmConfig.current, force: true)
        }
    }

    func cancelExtraAlarm() {
        q.async {
            ExtraAlarm.clear()
            self.publish { self.extraAlarmNote = "Extra alarm off" }
            self.applyAlarm(AlarmConfig.current, force: true)   // the wake-up alarm goes back on the band
        }
    }

    // MARK: alarm watchdog

    /// Every 10 minutes (every minute in the half hour before it rings), ask the band which alarm it holds. If it
    /// lost it (band restart, reconnect, anything) and "Keep the alarm armed" is on, the same alarm goes back on.
    private func checkBandAlarmIfDue() {
        guard dataChannel, Date() >= nextAlarmCheck else { return }
        guard let s = bandShould, s.fire.timeIntervalSinceNow > 65 else { nextAlarmCheck = Date().addingTimeInterval(60); return }
        nextAlarmCheck = Date().addingTimeInterval(s.fire.timeIntervalSinceNow < 30 * 60 ? 60 : 600)
        verifying = true
        readbackRetried = !AlarmConfig.current.autoRearm      // off: only report, don't fix
        send(.getAlarm, [4, Self.alarmSlot])
    }

    /// Check the band's alarm on the next heartbeat (e.g. after the band restarted).
    func checkBandAlarmSoon() { q.async { self.nextAlarmCheck = .distantPast } }

    /// Forget the band and search again (after re-pairing in pairing mode).
    func forgetBand() {
        q.async {
            if let b = self.band { self.central.cancelPeripheralConnection(b) }
            self.band = nil
            self.savedBandID = nil
            self.bondAttempts = 0
            self.reconnect()
        }
    }

    // MARK: helpers

    private func publish(_ change: @escaping () -> Void) { DispatchQueue.main.async(execute: change) }

    private func note(_ s: String) {
        let line = "\(Self.clock.string(from: Date()))  \(s)"
        publish { self.log = Array((self.log + [line]).suffix(1500)) }
        Self.appendToLogFile("\(Self.fileStamp.string(from: Date()))  \(s)\n")
    }

    /// The log is also kept in Documents/bandlab-log.txt (Files app › On My iPhone › Band Lab), last ~2 MB, so a
    /// whole night can be looked at the next day.
    private static let logURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("bandlab-log.txt")
    private static let fileStamp: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"; return f }()

    private static func appendToLogFile(_ line: String) {
        guard let data = line.data(using: .utf8) else { return }
        if let h = try? FileHandle(forWritingTo: logURL) {
            defer { try? h.close() }
            if let size = try? h.seekToEnd(), size > 2_000_000 {
                try? h.close()
                if let old = try? Data(contentsOf: logURL) {
                    try? (old.suffix(1_000_000) + data).write(to: logURL)
                }
                return
            }
            try? h.write(contentsOf: data)
        } else {
            try? data.write(to: logURL)
        }
    }

    private static let clock: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f }()

    private func setStatus(_ s: Status) { publish { self.status = s } }

    private func send(_ cmd: Cmd, _ args: [UInt8] = [0]) {
        guard let band, let toBand else { return }
        seq = seq &+ 1
        let frame = Whoop5Framing.command(cmd.rawValue, args: args, sequence: seq)
        band.writeValue(Data(frame), for: toBand, type: .withResponse)   // the band ignores writes without response
    }

    private func reconnect() {
        guard central.state == .poweredOn else { return }
        if let id = savedBandID, let p = central.retrievePeripherals(withIdentifiers: [id]).first {
            attach(p)
            setStatus(.connecting)
            central.connect(p)   // a pending connect never times out: iOS completes it whenever the band is in range
            return
        }
        if let p = central.retrieveConnectedPeripherals(withServices: [Self.whoopService]).first {
            attach(p)
            central.connect(p)
            return
        }
        setStatus(.searching)
        central.scanForPeripherals(withServices: [Self.whoopService], options: nil)
    }

    private func attach(_ p: CBPeripheral) {
        band = p
        p.delegate = self
        savedBandID = p.identifier
    }

    // MARK: reading stored data again

    /// The band keeps ~3 weeks in a ring and serves it from its sync position. Acknowledging an OLDER page during a
    /// transfer moves that position back (method and limits: download.py backfill), and normal acknowledging then
    /// walks it forward to the newest page again. Nothing is erased; if the link drops, the next sync carries on.
    private struct Reread {
        var days: Int
        var moved = false            // the sync position has been moved back
        var settling = false         // chunks sent before the move may still arrive: save, don't acknowledge
        var startPage = 0, jump = 0, total = 0      // jump = pages the position was moved back
        var tries = 0
        var seconds = 0, first = Int.max, last = 0
    }
    private static let pagesPerDay = 245 * 24

    func rereadFromBand(days: Int) {
        q.async {
            guard self.dataChannel, self.reread == nil else { return }
            self.reread = Reread(days: max(1, min(7, days)))
            self.publish { self.rereading = true; self.rereadNote = "" }
            self.note("re-read: asked for the last \(days) day(s)")
            self.startSync(force: true)      // if a sync is already running, its next chunk starts the re-read
        }
    }

    func stopReread() { q.async { self.endReread("Stopped. What was read so far is saved.") } }

    private func endReread(_ text: String) {
        guard let r = reread else { return }
        reread = nil
        var t = text
        if r.seconds > 0 {
            let f = { (u: Int) in Self.dayTime.string(from: Date(timeIntervalSince1970: TimeInterval(u))) }
            t += String(format: " Read %.1f h of data, %@ to %@.", Double(r.seconds) / 3600, f(r.first), f(r.last))
        }
        note("re-read: \(t)")
        publish {
            self.rereading = false
            self.rereadNote = t
            if r.seconds > 0 { Engine.shared.recompute(days: r.days + 1) }
        }
    }

    /// What to answer a finished chunk with: its own token (normal), an older position (starts the re-read), or
    /// nothing (a leftover chunk from before the move; acknowledging it would jump forward again).
    private func answer(to token: [UInt8]) -> [UInt8]? {
        guard var r = reread, token.count == 8 else { return token }
        let page = Int(token[0]) | Int(token[1]) << 8 | Int(token[2]) << 16 | Int(token[3]) << 24
        if !r.moved {
            guard let range = lastRange, let behind = range.pagesBehind else { return token }
            let total = Int(range.totalPages), span = r.days * Self.pagesPerDay
            guard span < total - 3000 else { endReread("That's further back than the band keeps."); return token }
            r.moved = true
            if Int(behind) >= span {                 // the normal sync already starts that far back
                reread = r
                return token
            }
            var start = Int(range.writePage) - span, wrap = Int(range.writeWrap)
            if start < 0 {
                guard wrap > 0 else { endReread("The band doesn't have data that far back."); return token }
                start += total; wrap -= 1
            }
            r.startPage = start; r.jump = span - Int(behind); r.total = total; r.settling = true
            reread = r
            note("re-read: moving from page \(range.trimPage) back to \(start)")
            return [start, wrap].flatMap { (v: Int) -> [UInt8] in (0..<4).map { UInt8((v >> ($0 * 8)) & 0xFF) } }
        }
        if r.settling {
            let ahead = (page - r.startPage + r.total) % r.total
            if ahead > r.jump / 2 { return nil }
            r.settling = false
            reread = r
        }
        return token
    }

    /// The band says the transfer is complete.
    private func historyComplete() {
        finishSync(complete: true)
        guard var r = reread else { return }
        if r.moved && !r.settling { endReread("Done."); return }
        // Either there was no chunk to answer yet (nothing new since the last sync), or the old transfer ended right
        // after the move. Ask again.
        r.tries += 1
        guard r.tries <= 5 else { endReread("The band didn't start sending older data. Try again in a few minutes."); return }
        let wait: Double = r.settling ? 2 : 60
        r.settling = false
        reread = r
        publish { self.syncNote = wait > 5 ? "Waiting a minute for the band…" : "Starting…" }
        q.asyncAfter(deadline: .now() + wait) { if self.reread != nil { self.startSync(force: true) } }
    }

    // MARK: band clock

    /// A band whose battery ran flat loses its clock (event RTC_LOST; it can restart in the year 2000), and until the
    /// clock is set it saves NO sensor data to its memory, so nights are lost. The clock is read on every connect and
    /// every hour, and set to the phone's time when it is off, unreadable, or doesn't answer in 10 s.
    /// Two forms exist for WHOOP 5/MG (open-source noop project: PROTOCOL_TRANSPORT.md, BLEManager.setClockPayload):
    ///   146: [revision 1][u32 Unix seconds][u16 fraction]    10 (older): [u32 Unix seconds][4 zero bytes]
    /// They are tried in turn until the band's own clock reads back right; a "success" reply alone proves nothing.
    private func checkBandClock() {
        nextClockCheck = Date().addingTimeInterval(3600)
        clockReplied = false
        send(.getClock, [1])
        clockTimeout()
    }

    private func clockTimeout() {
        clockRound += 1
        let round = clockRound
        q.asyncAfter(deadline: .now() + 10) {
            if round == self.clockRound && !self.clockReplied && self.dataChannel { self.setBandClock(reason: "no answer to the time check") }
        }
    }

    /// `off`: band time minus phone time, nil when the band couldn't say.
    private func clockAnswer(off: Int?) {
        clockReplied = true
        // A set is applied when the band gets to it (up to ~4 s late), so be lenient right after one.
        if let off, abs(off) <= (clockTries > 0 ? 10 : 5) {
            guard clockTries > 0 else { return }
            clockTries = 0
            note("band clock set ✓")
            publish { self.clockNote = "Band clock set ✓ It records again from now on." }
            applyAlarm(AlarmConfig.current, force: true)        // the alarm time is in band time
            startSync(force: true)
        } else {
            setBandClock(reason: off.map { "it was \($0) s off" } ?? "the band couldn't report its time")
        }
    }

    private func setBandClock(reason: String) {
        guard dataChannel else { return }
        guard clockTries < 4 else {
            clockTries = 0
            nextClockCheck = Date().addingTimeInterval(600)
            note("⚠️ the band didn't accept the time (\(reason)), trying again in 10 min")
            publish { self.clockNote = "⚠️ The band didn't accept the time. Trying again in 10 minutes." }
            return
        }
        let now = UInt32(Date().timeIntervalSince1970.rounded())
        let le = (0..<4).map { UInt8((now >> ($0 * 8)) & 0xFF) }
        let newer = clockTries % 2 == 0
        clockTries += 1
        if newer { send(.setClock, [1] + le + [0, 0]) } else { send(.setClockOld, le + [0, 0, 0, 0]) }
        note("setting band clock, form \(newer ? 146 : 10) (\(reason))")
        publish { self.clockNote = "Setting the band's clock…" }
        q.asyncAfter(deadline: .now() + 5) {
            guard self.dataChannel else { return }
            self.clockReplied = false
            self.send(.getClock, [1])                           // read back: clockAnswer decides
            self.clockTimeout()
        }
    }

    /// More › Missing nights button.
    func setClockNow() { q.async { self.clockTries = 0; self.setBandClock(reason: "asked for") } }

    /// After a sync: is the band really saving data while it is worn? If not, its clock is checked again right away.
    private func checkRecording() {
        let now = Date()
        let age = Int(now.timeIntervalSince1970) - UserDefaults.standard.integer(forKey: "lastBandRecord")
        let worn = now.timeIntervalSince(lastWorn) < 60 && now.timeIntervalSince(wornSince) > 45 * 60
        let bad = worn && age > 45 * 60
        if bad {
            note("⚠️ the band is worn but its newest saved second is \(age / 60) min old")
            if clockTries == 0 { checkBandClock() }
        }
        if worn || age < 45 * 60 { publish { self.notRecording = bad } }
    }

    // MARK: sync

    private func startSync(force: Bool = false) {
        guard dataChannel, !syncing else { return }
        let interval: TimeInterval = reread != nil ? 20 : WakeGuard.shared.ringing ? 20 : (liveWanted || WakeGuard.shared.active) ? 60 : 15 * 60   // every minute while Live is open or waking you
        if !force && Date().timeIntervalSince(lastSyncAttempt) < interval { return }
        syncing = true
        syncStarted = Date()
        lastSyncAttempt = Date()
        lastHistoryFrame = Date()
        recordsThisSync = 0
        lastRange = nil
        pending.removeAll()
        setStatus(.syncing)
        publish { self.syncNote = "Asking the band for new data…" }
        send(.getDataRange)
        send(.sendHistory)
    }

    private func finishSync(complete: Bool) {
        Store.shared.saveRecords(pending)
        pending.removeAll()
        syncing = false
        setStatus(.connected)
        UserDefaults.standard.set(newestRecord, forKey: "lastBandRecord")
        checkRecording()
        if recordsThisSync == 0 && complete == false {
            // The band answered but sent nothing: on firmware 50.43.x that is the WHOOP token lock.
            publish { self.historyLocked = true; self.syncNote = "Band is not releasing stored data (token lock). Live heart rate still works." }
            UserDefaults.standard.set(true, forKey: "historyLocked")
            send(.abortHistory)
            note("history: nothing received, treating as locked")
            endReread("The band sent no stored data.")
            NotificationCenter.default.post(name: .bandSynced, object: nil)    // nights can still come from live heart rate
            return
        }
        let now = Date()
        UserDefaults.standard.set(now, forKey: "lastSync")
        UserDefaults.standard.set(false, forKey: "historyLocked")
        let n = recordsThisSync
        publish {
            self.historyLocked = false
            self.lastSync = now
            self.syncNote = n > 0 ? "Synced \(n / 60) min of data" : "Up to date"
        }
        note("history: \(n) records")
        NotificationCenter.default.post(name: .bandSynced, object: nil)
        applyAlarm(AlarmConfig.current, force: false)
    }

    /// Called on every heart-rate notification (≈1/s, also in the background): watchdogs and periodic sync.
    private func tick() {
        WakeGuard.shared.tick(link: self)
        checkBandAlarmIfDue()
        if dataChannel && Date() >= nextClockCheck { checkBandClock() }
        if Date().timeIntervalSince(lastTickPost) >= 10 {
            lastTickPost = Date()
            NotificationCenter.default.post(name: .bandTick, object: nil)
        }
        if syncing {
            let idle = Date().timeIntervalSince(lastHistoryFrame)
            if recordsThisSync == 0 && Date().timeIntervalSince(syncStarted) > 25 {
                // Nothing came back. Right after a good sync that just means "nothing new yet" — only call it the
                // WHOOP data lock when there hasn't been a successful sync for a while.
                let recent = (lastSync.map { Date().timeIntervalSince($0) < 15 * 60 } ?? false)
                if recent && reread != nil { historyComplete() } else { finishSync(complete: recent) }
            }
            else if idle > 30 { finishSync(complete: true) }   // link went quiet: keep what we have, retry later
        } else {
            startSync()
        }
    }

    private func handle(frame raw: [UInt8]) {
        guard let packet = try? Whoop5Decoder.decode(raw) else { return }
        switch packet {
        case let .record(h, _):
            if var r = reread, r.moved, h.layout == 18 {
                r.seconds += 1
                r.first = min(r.first, Int(h.unix))
                r.last = max(r.last, Int(h.unix))
                reread = r
            }
            if h.layout == 18 && abs(Int(h.unix) - Int(Date().timeIntervalSince1970)) < 30 * 86_400 { newestRecord = max(newestRecord, Int(h.unix)) }
            pending.append((h.layout, h.unix, h.subsec, raw))
            recordsThisSync += 1
            lastHistoryFrame = Date()
        case let .metadata(m):
            if m.type == 2, let token = m.endToken {
                Store.shared.saveRecords(pending)          // commit first …
                pending.removeAll()
                if let reply = answer(to: token), let ack = Whoop5Framing.historyAck(endToken: reply, sequence: seq &+ 1), let band, let toBand {
                    seq = seq &+ 1
                    band.writeValue(Data(ack), for: toBand, type: .withResponse)   // … then acknowledge
                }
                lastHistoryFrame = Date()
                if let t = m.unix {
                    let d = Date(timeIntervalSince1970: TimeInterval(t))
                    publish { self.syncNote = "Downloading… up to \(Self.dayTime.string(from: d))" }
                }
            } else if m.type == 3 {
                historyComplete()
            }
        case let .realtimeHR(r):
            onLive(hr: Int(r.heartRate), rr: r.rrMs, unix: Int(r.unix), source: "band")
        case let .event(e):
            Store.shared.saveEvent(unix: e.unix, name: e.name)
            // A double-tap happening now (not one replayed from stored history) pauses the wake-up buzz.
            let bandNow = Int(Date().timeIntervalSince1970) + clockOffset
            if abs(Int(e.unix) - bandNow) < 60 {
                NotificationCenter.default.post(name: .bandEvent, object: BandEvent(
                    number: e.number, name: e.name, date: Date(timeIntervalSince1970: TimeInterval(Int(e.unix) - clockOffset))))
            }
            if e.number == 14 && abs(Int(e.unix) - bandNow) < 60 { WakeGuard.shared.doubleTap() }
            if e.name == "BOOT" || e.name.contains("CONNECTION_UP") { nextAlarmCheck = Date().addingTimeInterval(5) }
            if e.name == "RTC_LOST" && abs(Int(e.unix) - bandNow) < 600 { q.asyncAfter(deadline: .now() + 2) { self.clockTries = 0; self.checkBandClock() } }
            if e.name.contains("ALARM_EXECUTED") || e.number == 57 {
                let rangAt = Date(timeIntervalSince1970: TimeInterval(Int(e.unix) - clockOffset))
                note("band alarm rang at \(Self.fileStamp.string(from: rangAt)) (\(e.name))")
                // Put the next alarm on once this one has finished ringing (an extra alarm may ring up to 250 s).
                let wait = max(90, Double(ExtraAlarm.stored?.seconds ?? 0) + 20)
                q.asyncAfter(deadline: .now() + wait) { self.applyAlarm(AlarmConfig.current, force: true) }
            }
            if let b = e.battery { publish { self.battery = Int(b.socPercent.rounded()) } }
        case let .commandResponse(c):
            if [10, 66, 67, 68, 69, 79, 122, 146, 147].contains(c.command) { alarmReply(c) }
            if let r = c.dataRange { lastRange = r }
            if let r = c.dataRange, let behind = r.pagesBehind {
                let hours = Double(behind) / 245
                publish { self.syncNote = String(format: "%.1f h of new data on the band", hours) }
            }
        default:
            break
        }
    }

    private static let dayTime: DateFormatter = { let f = DateFormatter(); f.dateFormat = "EEE HH:mm"; return f }()

    private func onLive(hr: Int, rr: [Int], unix: Int, source: String) {
        guard hr > 0 else { return }
        rrWindow = Array((rrWindow + rr.filter { (300...2000).contains($0) }).suffix(61))
        let rmssd = Whoop5Experimental.rmssdMs(rrWindow)
        publish { self.liveHR = hr; if !rr.isEmpty { self.liveRR = rr }; self.liveRMSSD = rmssd ?? self.liveRMSSD }
        SexSession.shared.onHR(hr)
        let now = Date()
        if now.timeIntervalSince(lastWorn) > 180 { wornSince = now }
        lastWorn = now
        // Every live second is kept as a backup in case the band saves nothing itself; the band's own data replaces
        // it once synced (Store.saveRecords). A live stamp from a band with a wrong clock gets the phone's time.
        let phone = Int(now.timeIntervalSince1970)
        let at = abs(unix - phone) > 30 ? phone : unix
        if at != lastLiveSaved {
            lastLiveSaved = at
            Store.shared.saveLive(unix: at, hr: hr, rr: rr, source: source)
        }
    }

    /// Standard Bluetooth Heart Rate Measurement (0x2A37): flags, HR (8 or 16 bit), optional energy, R-R in 1/1024 s.
    private func parseStandardHR(_ d: [UInt8]) -> (Int, [Int])? {
        guard d.count >= 2 else { return nil }
        let flags = d[0]
        var i = 1
        let hr: Int
        if flags & 0x01 != 0 { guard d.count >= 3 else { return nil }; hr = Int(d[1]) | Int(d[2]) << 8; i = 3 }
        else { hr = Int(d[1]); i = 2 }
        if flags & 0x08 != 0 { i += 2 }
        var rr: [Int] = []
        if flags & 0x10 != 0 {
            while i + 1 < d.count {
                let ticks = Int(d[i]) | Int(d[i + 1]) << 8
                rr.append((ticks * 1000 + 512) / 1024)
                i += 2
            }
        }
        return (hr, rr)
    }
}

// MARK: - CBCentralManagerDelegate

extension BandLink: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn { reconnect() } else { setStatus(.bluetoothOff) }
    }

    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        if let p = (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral])?.first {
            attach(p)
            note("restored by iOS")
            if p.state == .connected { p.discoverServices([Self.whoopService, Self.hrService, Self.batteryService]) }
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        central.stopScan()
        attach(peripheral)
        note("found \(peripheral.name ?? "band")")
        setStatus(.connecting)
        central.connect(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        note("connected")
        setStatus(.connecting)
        notifying.removeAll()
        reassemblers.removeAll()
        peripheral.discoverServices([Self.whoopService, Self.hrService, Self.batteryService])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        note("connect failed: \(error?.localizedDescription ?? "?")")
        central.connect(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        note("disconnected")
        pending.removeAll()          // not acknowledged, so the band sends it again next time
        syncing = false
        toBand = nil
        publish { self.dataChannel = false; self.liveHR = nil }
        setStatus(.searching)
        central.connect(peripheral)  // pending connect: iOS reconnects (and wakes us) when the band is back
    }
}

// MARK: - CBPeripheralDelegate

extension BandLink: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        for s in peripheral.services ?? [] { peripheral.discoverCharacteristics(nil, for: s) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for c in service.characteristics ?? [] {
            switch c.uuid {
            case Self.hrMeasurement:
                peripheral.setNotifyValue(true, for: c)
            case Self.batteryLevel:
                peripheral.readValue(for: c)
                if c.properties.contains(.notify) { peripheral.setNotifyValue(true, for: c) }
            case Self.toBandChar:
                toBand = c
                setStatus(.bonding)
                // A write that needs encryption makes iOS start pairing; subscribe only after it succeeds.
                send(.getHello, [1])
            default:
                break
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == Self.toBandChar else { return }
        if let error {
            let code = (error as NSError).code
            let authErrors = [CBATTError.Code.insufficientAuthentication.rawValue,
                              CBATTError.Code.insufficientEncryption.rawValue]
            if authErrors.contains(code) && bondAttempts < 5 {
                bondAttempts += 1
                note("pairing needed (attempt \(bondAttempts))")
                q.asyncAfter(deadline: .now() + 3) { self.send(.getHello, [1]) }
            } else {
                note("write failed: \(error.localizedDescription)")
            }
            return
        }
        bondAttempts = 0
        guard notifying.isEmpty, let svc = characteristic.service else { return }
        for c in svc.characteristics ?? [] where Self.notifyChars.contains(c.uuid) {
            peripheral.setNotifyValue(true, for: c)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard Self.notifyChars.contains(characteristic.uuid) else { return }
        if let error { note("subscribe failed: \(error.localizedDescription)"); return }
        notifying.insert(characteristic.uuid)
        if notifying.count == Self.notifyChars.count {
            note("data channel open")
            publish { self.dataChannel = true }
            setStatus(.connected)
            if liveWanted { send(.toggleRealtimeHR, [1]) }
            clockTries = 0
            checkBandClock()
            q.asyncAfter(deadline: .now() + 2) { self.applyAlarm(AlarmConfig.current, force: true) }
            q.asyncAfter(deadline: .now() + 1) { self.startSync(force: true) }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let value = characteristic.value else { return }
        let bytes = [UInt8](value)
        switch characteristic.uuid {
        case Self.hrMeasurement:
            if let m = parseStandardHR(bytes) {
                onLive(hr: m.0, rr: m.1, unix: Int(Date().timeIntervalSince1970), source: "hrs")
            }
            if status == .searching || status == .connecting { setStatus(dataChannel ? .connected : .connecting) }
            tick()
        case Self.batteryLevel:
            if let b = bytes.first { publish { self.battery = Int(b) } }
        default:
            guard Self.notifyChars.contains(characteristic.uuid) else { return }
            var r = reassemblers[characteristic.uuid] ?? Whoop5Reassembler()
            let frames = r.feed(bytes)
            reassemblers[characteristic.uuid] = r
            frames.forEach(handle(frame:))
        }
    }
}

/// The extra (one-off) alarm, saved so every sync and reconnect keeps it on the band until it has rung.
struct ExtraAlarm: Codable {
    var fire: Date
    var effects: [UInt8]
    var seconds: Int

    /// Alarm pattern block: effects[8], effect loops u16 (0), pattern loops u8 (7), duration in seconds u8.
    var pattern: [UInt8] { effects + [0, 0, 7, UInt8(max(5, min(250, seconds)))] }

    private static let key = "extraAlarm"

    static var stored: ExtraAlarm? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(ExtraAlarm.self, from: $0) }
    }

    /// The saved extra alarm if it's still far enough ahead for the band to take it (60 s minimum).
    static var pending: ExtraAlarm? {
        guard let x = stored else { return nil }
        return x.fire.timeIntervalSinceNow > 62 ? x : nil
    }

    func save() { UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key) }
    static func clear() { UserDefaults.standard.removeObject(forKey: key) }
}

/// What the band should be holding: time, pattern block, and whether it's the extra alarm.
struct BandAlarmState: Codable {
    var fire: Date
    var pattern: [UInt8]
    var extra: Bool
}
