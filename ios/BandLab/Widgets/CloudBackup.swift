import Foundation
import UIKit

/// Daily backup of the database to a folder the user picks in the Files app (iCloud Drive, OneDrive, ...), which the
/// cloud provider then syncs to their other devices. No accounts, no servers.
///
/// Once a day (checked on every `.bandTick`, also in the background while the band is connected, and whenever the
/// app comes to the foreground) it writes:
///  - `bandlab-YYYY-MM-DD.sqlite`: a consistent copy of the whole database (`Store.backup(to:)`, `VACUUM INTO`);
///  - `nights.csv`: one row per night/nap with every numeric field, for spreadsheets.
/// The newest 3 database copies are kept, older ones are deleted (each copy holds all nightly results ever, so 3 is
/// plenty and keeps the folder small). Raw second-by-second band data is kept permanently in `raw/raw-YYYY-MM-DD.bin`,
/// one file per finished day (about 3 MB/day): the phone only deletes raw data after it is archived here.
///
/// raw file format (little-endian, repeated): u32 start unix, u32 end unix, u32 frame count, u32 blob length, blob
/// (zlib-compressed frames, each u16 length + bytes). `lab/read_raw_archive.py` reads it on the PC.
final class CloudBackup: ObservableObject {
    static let shared = CloudBackup()

    @Published private(set) var folderName: String?
    @Published private(set) var lastBackup: Date?
    @Published private(set) var lastSize: Int64?
    @Published private(set) var error: String?
    /// The saved folder can no longer be opened: the user has to pick it again.
    @Published private(set) var accessLost = false
    @Published private(set) var running = false

    static let keepCopies = 3
    private static let interval: TimeInterval = 86_400
    private static let retryAfter: TimeInterval = 3600      // after a failed automatic attempt

    private enum Key {
        static let bookmark = "backup.bookmark"
        static let folder = "backup.folderName"
        static let last = "backup.last"
        static let size = "backup.size"
        static let error = "backup.error"
        static let lost = "backup.accessLost"
    }

    private let defaults = UserDefaults.standard
    private let work = DispatchQueue(label: "bandlab.backup", qos: .utility)
    private var busy = false                    // work queue only
    private var lastAttempt = Date.distantPast  // work queue only
    private var started = false

    private init() {
        folderName = defaults.string(forKey: Key.folder)
        lastBackup = defaults.object(forKey: Key.last) as? Date
        lastSize = (defaults.object(forKey: Key.size) as? NSNumber)?.int64Value
        error = defaults.string(forKey: Key.error)
        accessLost = defaults.bool(forKey: Key.lost)
    }

    func start() {
        guard !started else { return }
        started = true
        let center = NotificationCenter.default
        center.addObserver(forName: .bandTick, object: nil, queue: nil) { [weak self] _ in self?.backUpIfDue() }
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { [weak self] _ in
            self?.backUpIfDue()
        }
    }

    // MARK: user actions

    /// Saves the folder picked in the Files picker and backs up right away.
    func setFolder(_ url: URL) {
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        do {
            let bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil,
                                                relativeTo: nil)
            defaults.set(bookmark, forKey: Key.bookmark)
            defaults.set(url.lastPathComponent, forKey: Key.folder)
            defaults.set(false, forKey: Key.lost)
            defaults.removeObject(forKey: Key.error)
            publish {
                self.folderName = url.lastPathComponent
                self.accessLost = false
                self.error = nil
            }
            backUpNow()
        } catch {
            fail("Couldn't remember that folder (\(error.localizedDescription)). Try another folder.", lost: true)
        }
    }

    /// Runs a backup now, whatever the time of the last one.
    func backUpNow() { work.async { self.perform() } }

    // MARK: scheduling

    private func backUpIfDue() {
        work.async {
            guard self.defaults.data(forKey: Key.bookmark) != nil,
                  Date().timeIntervalSince(self.lastAttempt) > Self.retryAfter else { return }
            if let last = self.defaults.object(forKey: Key.last) as? Date,
               Date().timeIntervalSince(last) < Self.interval { return }
            self.perform()
        }
    }

    // MARK: the backup itself (work queue)

    private enum BackupError: LocalizedError {
        case noFolder, accessLost, database(String)
        var errorDescription: String? {
            switch self {
            case .noFolder: return "Choose a backup folder first."
            case .accessLost: return "Band Lab lost access to the backup folder. Choose the folder again."
            case let .database(msg): return "Couldn't copy the database: \(msg)"
            }
        }
    }

    private func perform() {
        guard !busy else { return }
        busy = true
        lastAttempt = Date()
        publish { self.running = true }
        defer { busy = false; publish { self.running = false } }
        do {
            let size = try writeBackup()
            let now = Date()
            defaults.set(now, forKey: Key.last)
            defaults.set(size, forKey: Key.size)
            defaults.removeObject(forKey: Key.error)
            defaults.set(false, forKey: Key.lost)
            publish {
                self.lastBackup = now
                self.lastSize = size
                self.error = nil
                self.accessLost = false
            }
        } catch BackupError.accessLost {
            fail(BackupError.accessLost.errorDescription!, lost: true)
        } catch let e as BackupError {
            fail(e.errorDescription ?? "Backup failed.", lost: false)
        } catch {
            fail("Couldn't write to the backup folder: \(error.localizedDescription) Band Lab tries again in an hour.",
                 lost: false)
        }
    }

    /// Writes the database copy and nights.csv, prunes old copies. Returns the size of the database copy.
    private func writeBackup() throws -> Int64 {
        guard let bookmark = defaults.data(forKey: Key.bookmark) else { throw BackupError.noFolder }
        var stale = false
        guard let folder = try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale) else {
            throw BackupError.accessLost
        }
        guard folder.startAccessingSecurityScopedResource() else { throw BackupError.accessLost }
        defer { folder.stopAccessingSecurityScopedResource() }
        if stale, let fresh = try? folder.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil,
                                                       relativeTo: nil) {
            defaults.set(fresh, forKey: Key.bookmark)
        }

        // 1. Consistent snapshot into the app's temp folder first: SQLite writes it with plain file I/O, then it is
        //    copied into the cloud folder with file coordination (what file providers like OneDrive expect).
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("bandlab-backup.sqlite")
        if let msg = Store.shared.backup(to: tmp) { throw BackupError.database(msg) }
        defer { try? FileManager.default.removeItem(at: tmp) }
        let size = ((try? FileManager.default.attributesOfItem(atPath: tmp.path)[.size]) as? Int64) ?? 0

        let name = "bandlab-\(Self.dayFormat.string(from: Date())).sqlite"
        try coordinated(writing: folder.appendingPathComponent(name)) { dest in
            if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
            try FileManager.default.copyItem(at: tmp, to: dest)
        }

        // 2. nights.csv (all nights and naps, oldest first)
        let csv = Data(Self.nightsCSV(Store.shared.nights(limit: 1_000_000)).utf8)
        try coordinated(writing: folder.appendingPathComponent("nights.csv")) { dest in
            try csv.write(to: dest, options: .atomic)
        }

        // 3. Archive every finished day of raw band data that isn't archived yet (never deleted by the app).
        try archiveRawDays(into: folder)

        // 4. Keep the newest database copies. The date in the name sorts correctly as text.
        let copies = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.range(of: #"^bandlab-\d{4}-\d{2}-\d{2}\.sqlite$"#, options: .regularExpression) != nil }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        for old in copies.dropFirst(Self.keepCopies) {
            var err: NSError?
            NSFileCoordinator().coordinate(writingItemAt: old, options: .forDeleting, error: &err) { url in
                try? FileManager.default.removeItem(at: url)
            }
        }
        return size
    }

    /// One file per finished local day, from the first un-archived day up to yesterday.
    private func archiveRawDays(into folder: URL) throws {
        let cal = Calendar.current
        let todayStart = Int(cal.startOfDay(for: Date()).timeIntervalSince1970)
        var through = defaults.object(forKey: "backup.rawThrough") as? Int ?? 0
        guard let oldest = Store.shared.oldestRaw() else { return }
        var dayStart = Int(cal.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(max(through, oldest)))).timeIntervalSince1970)
        let rawDir = folder.appendingPathComponent("raw", isDirectory: true)
        try? FileManager.default.createDirectory(at: rawDir, withIntermediateDirectories: true)
        while dayStart < todayStart {
            guard let next = cal.date(byAdding: .day, value: 1, to: Date(timeIntervalSince1970: TimeInterval(dayStart)))
            else { break }
            let dayEnd = Int(next.timeIntervalSince1970)
            let chunks = Store.shared.rawChunks(from: dayStart, to: dayEnd)
            if !chunks.isEmpty {
                var out = Data()
                func u32(_ v: Int) { var x = UInt32(truncatingIfNeeded: v).littleEndian; out.append(Data(bytes: &x, count: 4)) }
                for c in chunks { u32(c.start); u32(c.end); u32(c.n); u32(c.data.count); out.append(contentsOf: c.data) }
                let name = "raw-\(Self.dayFormat.string(from: Date(timeIntervalSince1970: TimeInterval(dayStart)))).bin"
                try coordinated(writing: rawDir.appendingPathComponent(name)) { dest in try out.write(to: dest, options: .atomic) }
            }
            through = dayEnd
            defaults.set(through, forKey: "backup.rawThrough")      // only after the day's file is safely written
            dayStart = dayEnd
        }
    }

    private func coordinated(writing url: URL, _ body: (URL) throws -> Void) throws {
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { dest in
            do { try body(dest) } catch { writeError = error }
        }
        if let coordinationError { throw coordinationError }
        if let writeError { throw writeError }
    }

    private func fail(_ message: String, lost: Bool) {
        defaults.set(message, forKey: Key.error)
        defaults.set(lost, forKey: Key.lost)
        publish {
            self.error = message
            self.accessLost = lost
        }
    }

    private func publish(_ change: @escaping () -> Void) { DispatchQueue.main.async(execute: change) }

    // MARK: CSV

    private static let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let timeFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    /// One row per night with every numeric field; empty cells where a value is missing. Local times plus unix s.
    static func nightsCSV(_ nights: [Night]) -> String {
        func num(_ v: Double?) -> String { v.map { String(format: "%.2f", $0) } ?? "" }
        func int(_ v: Int?) -> String { v.map(String.init) ?? "" }
        func time(_ unix: Int) -> String { timeFormat.string(from: Date(timeIntervalSince1970: TimeInterval(unix))) }
        var lines = ["onset_local,wake_local,onset_unix,wake_unix,is_nap,in_bed_min,asleep_min,efficiency_pct,"
            + "sleep_need_min,sleep_performance_pct,recovery_pct,hrv_ms,rhr_bpm,resp_rate_bpm,skin_temp_c,"
            + "skin_temp_dev_c,spo2_pct,day_strain,calories_kcal,steps,avg_hr_bpm,max_hr_bpm,active_min,source"]
        for n in nights {
            let fields: [String] = [
                time(n.onset), time(n.wake), String(n.onset), String(n.wake), n.isNap == true ? "1" : "0",
                num(n.inBedMin), num(n.asleepMin), num(n.efficiency), num(n.sleepNeedMin), num(n.sleepPerformance),
                num(n.recovery), num(n.hrv), num(n.rhr), num(n.respRate), num(n.skinTempC), num(n.skinTempDev),
                num(n.spo2), num(n.dayStrain), num(n.calories), int(n.steps), num(n.avgHR), num(n.maxHR),
                num(n.activeMin), n.source,
            ]
            lines.append(fields.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
