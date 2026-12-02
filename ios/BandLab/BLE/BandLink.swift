import CoreBluetooth
import Foundation
import Whoop5Protocol

extension Notification.Name {
    static let bandSynced = Notification.Name("bandSynced")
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
             getHello = 145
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
    private var pendingAlarm: (fire: Date, pattern: [UInt8])?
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

    /// Arms the band for the next occurrence of the saved alarm (or turns it off).
    func armAlarm(force: Bool = false) { q.async { self.applyAlarm(AlarmConfig.current, force: force) } }

    /// Rings the band ~3 s from now with this pattern, then re-arms the real alarm.
    func testAlarm(_ a: AlarmConfig) {
        q.async {
            guard self.dataChannel else { self.publish { self.alarmNote = "Band not connected" }; return }
            self.setAlarm(at: Date().addingTimeInterval(3), pattern: a.patternBytes)
            self.publish { self.alarmNote = "Test: the band should vibrate in a few seconds…" }
            self.q.asyncAfter(deadline: .now() + Double(a.durationSeconds) + 8) { self.applyAlarm(AlarmConfig.current, force: true) }
        }
    }

    func stopVibration() {
        q.async {
            self.send(.stopHaptics, [1])
            self.q.asyncAfter(deadline: .now() + 1) { self.applyAlarm(AlarmConfig.current, force: true) }
        }
    }

    /// One of the band's built-in vibration presets (quick check that haptics work).
    func buzzPreset() { q.async { self.send(.runHaptics, [2, 2, 0, 0, 0]) } }

    private func applyAlarm(_ a: AlarmConfig, force: Bool) {
        guard dataChannel else { publish { self.alarmNote = "Will be set on the band when it connects" }; return }
        guard let fire = a.nextFire() else {
            send(.disableAlarm, [1, 0xFF])
            armedKey = ""
            publish { self.alarmNote = "Alarm off" }
            return
        }
        let key = "\(Int(fire.timeIntervalSince1970))-\(a.patternBytes)"
        if !force && key == armedKey { return }
        armedKey = key
        setAlarm(at: fire, pattern: a.patternBytes)
        let when = Self.dayTime.string(from: fire)
        publish { self.alarmNote = "Setting the band alarm for \(when)…" }
    }

    private func setAlarm(at fire: Date, pattern: [UInt8]) {
        pendingAlarm = (fire, pattern)
        let t = UInt32(fire.timeIntervalSince1970)
        let time: [UInt8] = [UInt8(t & 0xFF), UInt8(t >> 8 & 0xFF), UInt8(t >> 16 & 0xFF), UInt8(t >> 24)]
        send(.setAlarm, [4, 1] + time + [0, 0] + pattern)      // revision 4: custom vibration pattern
    }

    private func alarmReply(_ c: CommandResponse) {
        note("alarm cmd \(c.command) result \(c.result) body \(c.body.map { String(format: "%02x", $0) }.joined())")
        guard c.command == Cmd.setAlarm.rawValue, c.result != 2, let p = pendingAlarm else { return }
        let when = Self.dayTime.string(from: p.fire)
        if c.result == 1 {
            publish { self.alarmNote = "Set on the band for \(when) ✓" }
            pendingAlarm = nil
        } else {
            // Custom pattern refused: fall back to the basic alarm with the band's default vibration.
            let t = UInt32(p.fire.timeIntervalSince1970)
            send(.setAlarm, [1, UInt8(t & 0xFF), UInt8(t >> 8 & 0xFF), UInt8(t >> 16 & 0xFF), UInt8(t >> 24), 0, 0])
            pendingAlarm = nil
            publish { self.alarmNote = "Set for \(when) with the band's default vibration (custom pattern not accepted)" }
        }
    }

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
        publish { self.log = Array((self.log + [line]).suffix(200)) }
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

    // MARK: sync

    private func startSync(force: Bool = false) {
        guard dataChannel, !syncing else { return }
        if !force && Date().timeIntervalSince(lastSyncAttempt) < 30 * 60 { return }
        syncing = true
        syncStarted = Date()
        lastSyncAttempt = Date()
        lastHistoryFrame = Date()
        recordsThisSync = 0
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
        if recordsThisSync == 0 && complete == false {
            // The band answered but sent nothing: on firmware 50.43.x that is the WHOOP token lock.
            publish { self.historyLocked = true; self.syncNote = "Band is not releasing stored data (token lock). Live heart rate still works." }
            UserDefaults.standard.set(true, forKey: "historyLocked")
            send(.abortHistory)
            note("history: nothing received, treating as locked")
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
        if syncing {
            let idle = Date().timeIntervalSince(lastHistoryFrame)
            if recordsThisSync == 0 && Date().timeIntervalSince(syncStarted) > 25 { finishSync(complete: false) }
            else if idle > 30 { finishSync(complete: true) }   // link went quiet: keep what we have, retry later
        } else {
            startSync()
        }
    }

    private func handle(frame raw: [UInt8]) {
        guard let packet = try? Whoop5Decoder.decode(raw) else { return }
        switch packet {
        case let .record(h, _):
            pending.append((h.layout, h.unix, h.subsec, raw))
            recordsThisSync += 1
            lastHistoryFrame = Date()
        case let .metadata(m):
            if m.type == 2, let token = m.endToken {
                Store.shared.saveRecords(pending)          // commit first …
                pending.removeAll()
                if let ack = Whoop5Framing.historyAck(endToken: token, sequence: seq &+ 1), let band, let toBand {
                    seq = seq &+ 1
                    band.writeValue(Data(ack), for: toBand, type: .withResponse)   // … then acknowledge
                }
                lastHistoryFrame = Date()
                if let t = m.unix {
                    let d = Date(timeIntervalSince1970: TimeInterval(t))
                    publish { self.syncNote = "Downloading… up to \(Self.dayTime.string(from: d))" }
                }
            } else if m.type == 3 {
                finishSync(complete: true)
            }
        case let .realtimeHR(r):
            onLive(hr: Int(r.heartRate), rr: r.rrMs, unix: Int(r.unix), source: "band")
        case let .event(e):
            Store.shared.saveEvent(unix: e.unix, name: e.name)
            if e.name.contains("ALARM_EXECUTED") {
                note("alarm rang")
                q.asyncAfter(deadline: .now() + 90) { self.applyAlarm(AlarmConfig.current, force: true) }
            }
            if let b = e.battery { publish { self.battery = Int(b.socPercent.rounded()) } }
        case let .commandResponse(c):
            if [66, 67, 68, 69, 79, 122].contains(c.command) { alarmReply(c) }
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
        // The band's own history already holds every second while the data channel works, so live seconds are
        // only stored when that is not available (no bond yet, or the WHOOP token lock).
        if unix != lastLiveSaved && (!dataChannel || historyLocked) {
            lastLiveSaved = unix
            Store.shared.saveLive(unix: unix, hr: hr, rr: rr, source: source)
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
            applyAlarm(AlarmConfig.current, force: true)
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
