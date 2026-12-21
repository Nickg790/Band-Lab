import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Local SQLite store. Raw band records are stored as zlib-compressed chunks (one per history chunk) and kept for
/// `rawRetentionDays`; nightly summaries and check-ins are kept forever (a few KB per day).
/// All access goes through one serial queue.
final class Store {
    static let shared = Store()

    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "bandlab.store")
    let url: URL

    private init() {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        url = dir.appendingPathComponent("bandlab.sqlite")
        sqlite3_open(url.path, &db)
        exec("PRAGMA journal_mode=WAL")
        exec("""
        CREATE TABLE IF NOT EXISTS raw_chunks (id INTEGER PRIMARY KEY, start INTEGER, end INTEGER, n INTEGER,
            data BLOB);
        CREATE INDEX IF NOT EXISTS raw_chunks_end ON raw_chunks (end);
        CREATE TABLE IF NOT EXISTS live_hr (unix INTEGER PRIMARY KEY, hr INTEGER, rr TEXT, source TEXT);
        CREATE TABLE IF NOT EXISTS events (unix INTEGER, name TEXT, PRIMARY KEY (unix, name));
        CREATE TABLE IF NOT EXISTS nights (onset INTEGER PRIMARY KEY, json TEXT);
        CREATE TABLE IF NOT EXISTS checkins (day TEXT PRIMARY KEY, json TEXT);
        CREATE TABLE IF NOT EXISTS whoop_days (day TEXT PRIMARY KEY, json TEXT);
        CREATE TABLE IF NOT EXISTS train (kind TEXT, key TEXT, json TEXT, PRIMARY KEY (kind, key));
        """)
        migrateLegacyRecords()
        seedBundledWhoopHistory()
    }

    /// The WHOOP history (physiological_cycles.csv, converted on the PC) is added to the app file before install,
    /// so it never sits on GitHub. Load it once — and again whenever a newer file is bundled.
    private func seedBundledWhoopHistory() {
        guard let file = Bundle.main.url(forResource: "whoop_days", withExtension: "json"),
              let data = try? Data(contentsOf: file),
              let days = try? JSONDecoder().decode([WhoopDay].self, from: data), !days.isEmpty else { return }
        let stamp = "\(data.count)-\(days.last?.day ?? "")"
        guard UserDefaults.standard.string(forKey: "bundledWhoopStamp") != stamp else { return }
        exec("BEGIN")
        for d in days {
            if let j = try? JSONEncoder().encode(d), let json = String(data: j, encoding: .utf8) {
                run("INSERT OR REPLACE INTO whoop_days VALUES (?,?)", [d.day, json])
            }
        }
        exec("COMMIT")
        UserDefaults.standard.set(stamp, forKey: "bundledWhoopStamp")
    }

    /// Version 0.1 stored every frame uncompressed in `records`: move them into compressed chunks once.
    private func migrateLegacyRecords() {
        let exists = rows("SELECT name FROM sqlite_master WHERE type='table' AND name='records'") { Store.text($0, 0) }
        guard !exists.isEmpty else { return }
        while true {
            let batch = rows("SELECT rowid, unix, raw FROM records ORDER BY rowid LIMIT 3600") {
                (Int(sqlite3_column_int64($0, 0)), Int(sqlite3_column_int64($0, 1)), Store.blob($0, 2))
            }
            guard let last = batch.last else { break }
            insertChunk(batch.map { (UInt32($0.1), $0.2) })
            run("DELETE FROM records WHERE rowid <= ?", [last.0])
        }
        exec("DROP TABLE records")
        exec("VACUUM")
    }

    // MARK: low level

    @discardableResult
    private func exec(_ sql: String) -> Bool {
        sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }

    private func prepare(_ sql: String) -> OpaquePointer? {
        var stmt: OpaquePointer?
        sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        return stmt
    }

    private func bind(_ stmt: OpaquePointer?, _ values: [Any?]) {
        for (i, v) in values.enumerated() {
            let idx = Int32(i + 1)
            switch v {
            case let x as Int: sqlite3_bind_int64(stmt, idx, Int64(x))
            case let x as Int64: sqlite3_bind_int64(stmt, idx, x)
            case let x as UInt32: sqlite3_bind_int64(stmt, idx, Int64(x))
            case let x as Double: sqlite3_bind_double(stmt, idx, x)
            case let x as String: sqlite3_bind_text(stmt, idx, x, -1, SQLITE_TRANSIENT)
            case let x as [UInt8]:
                x.withUnsafeBytes { buf in
                    _ = sqlite3_bind_blob(stmt, idx, buf.baseAddress, Int32(x.count), SQLITE_TRANSIENT)
                }
            default: sqlite3_bind_null(stmt, idx)
            }
        }
    }

    private func run(_ sql: String, _ values: [Any?] = []) {
        let stmt = prepare(sql)
        bind(stmt, values)
        sqlite3_step(stmt)
        sqlite3_finalize(stmt)
    }

    private func rows<T>(_ sql: String, _ values: [Any?] = [], _ map: (OpaquePointer?) -> T) -> [T] {
        let stmt = prepare(sql)
        bind(stmt, values)
        var out: [T] = []
        while sqlite3_step(stmt) == SQLITE_ROW { out.append(map(stmt)) }
        sqlite3_finalize(stmt)
        return out
    }

    private static func text(_ s: OpaquePointer?, _ i: Int32) -> String {
        guard let c = sqlite3_column_text(s, i) else { return "" }
        return String(cString: c)
    }

    private static func blob(_ s: OpaquePointer?, _ i: Int32) -> [UInt8] {
        let n = Int(sqlite3_column_bytes(s, i))
        guard n > 0, let p = sqlite3_column_blob(s, i) else { return [] }
        return Array(UnsafeRawBufferPointer(start: p, count: n))
    }

    // MARK: raw history frames (compressed chunks)

    private func insertChunk(_ frames: [(unix: UInt32, raw: [UInt8])]) {
        guard !frames.isEmpty else { return }
        var packed = Data()
        for f in frames {
            let n = UInt16(f.raw.count)
            packed.append(contentsOf: [UInt8(n & 0xFF), UInt8(n >> 8)])
            packed.append(contentsOf: f.raw)
        }
        let blob: Data = (try? (packed as NSData).compressed(using: .zlib)).map { $0 as Data } ?? packed
        let ts = frames.map(\.unix)
        run("INSERT INTO raw_chunks (start, end, n, data) VALUES (?,?,?,?)",
            [ts.min()!, ts.max()!, frames.count, [UInt8](blob)])
    }

    private static func unpack(_ blob: [UInt8]) -> [[UInt8]] {
        let data = Data(blob)
        let plain: Data = (try? (data as NSData).decompressed(using: .zlib)).map { $0 as Data } ?? data
        let bytes = [UInt8](plain)
        var out: [[UInt8]] = [], i = 0
        while i + 2 <= bytes.count {
            let n = Int(bytes[i]) | Int(bytes[i + 1]) << 8
            i += 2
            guard i + n <= bytes.count else { break }
            out.append(Array(bytes[i..<i + n]))
            i += n
        }
        return out
    }

    /// Saves one history chunk. Called BEFORE that chunk is acknowledged to the band.
    func saveRecords(_ batch: [(layout: UInt8, unix: UInt32, subsec: UInt16, raw: [UInt8])]) {
        guard !batch.isEmpty else { return }
        queue.sync {
            insertChunk(batch.map { ($0.unix, $0.raw) })
            // The band's own seconds replace the live backup for the same time (only where they are complete).
            let t = batch.filter { $0.layout == 18 }.map { Int($0.unix) }
            if let lo = t.min(), let hi = t.max(), Double(hi - lo + 1) <= 1.2 * Double(Set(t).count) {
                flushLive()
                run("DELETE FROM live_hr WHERE unix BETWEEN ? AND ?", [lo, hi])
            }
        }
    }

    /// Raw frames of one layout between two times, oldest first, duplicates (re-reads) removed.
    func rawRecords(layout: UInt8, from: Int, to: Int) -> [[UInt8]] {
        let blobs: [[UInt8]] = queue.sync {
            rows("SELECT data FROM raw_chunks WHERE end >= ? AND start <= ? ORDER BY start", [from, to]) { Store.blob($0, 0) }
        }
        var seen = Set<UInt64>()
        var out: [(UInt32, [UInt8])] = []
        for b in blobs {
            for f in Store.unpack(b) where f.count > 21 && f[9] == layout {
                let t = UInt32(f[15]) | UInt32(f[16]) << 8 | UInt32(f[17]) << 16 | UInt32(f[18]) << 24
                guard Int(t) >= from, Int(t) <= to else { continue }
                let key = UInt64(t) << 16 | UInt64(f[19]) | UInt64(f[20]) << 8
                if seen.insert(key).inserted { out.append((t, f)) }
            }
        }
        return out.sorted { $0.0 < $1.0 }.map(\.1)
    }

    func recordSpan() -> (Int, Int, Int)? {
        queue.sync {
            rows("SELECT MIN(start), MAX(end), SUM(n) FROM raw_chunks") {
                (Int(sqlite3_column_int64($0, 0)), Int(sqlite3_column_int64($0, 1)), Int(sqlite3_column_int64($0, 2)))
            }.first.flatMap { $0.2 > 0 ? $0 : nil }
        }
    }

    // MARK: live heart rate (standard heart-rate service or the band's own live stream)

    private var liveBuffer: [(unix: Int, hr: Int, rr: String, source: String)] = []

    /// Called every second, so rows are written 30 at a time.
    func saveLive(unix: Int, hr: Int, rr: [Int], source: String) {
        queue.async {
            self.liveBuffer.append((unix, hr, rr.map(String.init).joined(separator: ","), source))
            if self.liveBuffer.count >= 30 { self.flushLive() }
        }
    }

    /// On the store queue only.
    private func flushLive() {
        guard !liveBuffer.isEmpty else { return }
        exec("BEGIN")
        for r in liveBuffer { run("INSERT OR REPLACE INTO live_hr VALUES (?,?,?,?)", [r.unix, r.hr, r.rr, r.source]) }
        exec("COMMIT")
        liveBuffer.removeAll()
    }

    func liveHR(from: Int, to: Int) -> [(unix: Int, hr: Int, rr: [Int])] {
        queue.sync {
            flushLive()
            return rows("SELECT unix, hr, rr FROM live_hr WHERE unix BETWEEN ? AND ? ORDER BY unix", [from, to]) { s in
                (Int(sqlite3_column_int64(s, 0)), Int(sqlite3_column_int64(s, 1)),
                 Store.text(s, 2).split(separator: ",").compactMap { Int($0) })
            }
        }
    }

    func saveEvent(unix: UInt32, name: String) {
        queue.async { self.run("INSERT OR IGNORE INTO events VALUES (?,?)", [unix, name]) }
    }

    // MARK: summaries

    func saveNight(_ n: Night) {
        guard let data = try? JSONEncoder().encode(n), let json = String(data: data, encoding: .utf8) else { return }
        queue.sync { run("INSERT OR REPLACE INTO nights VALUES (?,?)", [n.onset, json]) }
    }

    func deleteNight(onset: Int) {
        queue.sync { run("DELETE FROM nights WHERE onset = ?", [onset]) }
    }

    func nights(limit: Int = 400) -> [Night] {
        let json: [String] = queue.sync {
            rows("SELECT json FROM nights ORDER BY onset DESC LIMIT ?", [limit]) { Store.text($0, 0) }
        }
        return Array(json.compactMap { try? JSONDecoder().decode(Night.self, from: Data($0.utf8)) }.reversed())
    }

    func saveCheckIn(_ c: CheckIn) {
        guard let data = try? JSONEncoder().encode(c), let json = String(data: data, encoding: .utf8) else { return }
        queue.sync { run("INSERT OR REPLACE INTO checkins VALUES (?,?)", [c.day, json]) }
    }

    func checkIns() -> [CheckIn] {
        queue.sync { rows("SELECT json FROM checkins ORDER BY day") { Store.text($0, 0) } }
            .compactMap { try? JSONDecoder().decode(CheckIn.self, from: Data($0.utf8)) }
    }

    func saveWhoopDays(_ days: [WhoopDay]) {
        queue.sync {
            exec("BEGIN")
            for d in days {
                if let data = try? JSONEncoder().encode(d), let json = String(data: data, encoding: .utf8) {
                    run("INSERT OR REPLACE INTO whoop_days VALUES (?,?)", [d.day, json])
                }
            }
            exec("COMMIT")
        }
    }

    func whoopDays() -> [WhoopDay] {
        queue.sync { rows("SELECT json FROM whoop_days ORDER BY day") { Store.text($0, 0) } }
            .compactMap { try? JSONDecoder().decode(WhoopDay.self, from: Data($0.utf8)) }
    }

    // MARK: training (Train tab: workouts, weigh-ins, the workout in progress, settings)

    func saveTrain(kind: String, key: String, json: String) {
        queue.sync { run("INSERT OR REPLACE INTO train VALUES (?,?,?)", [kind, key, json]) }
    }

    func deleteTrain(kind: String, key: String) {
        queue.sync { run("DELETE FROM train WHERE kind = ? AND key = ?", [kind, key]) }
    }

    /// Every saved document of one kind, ordered by key.
    func trainDocs(kind: String) -> [(key: String, json: String)] {
        queue.sync {
            rows("SELECT key, json FROM train WHERE kind = ? ORDER BY key", [kind]) { (Store.text($0, 0), Store.text($0, 1)) }
        }
    }

    // MARK: housekeeping

    /// Deletes raw records and live seconds older than `days`; summaries stay. Returns the file size afterwards.
    @discardableResult
    func prune(keepDays days: Int) -> Int64 {
        var cutoff = Int(Date().timeIntervalSince1970) - days * 86_400
        // Never delete raw data the backup hasn't archived yet (when a backup folder is set), up to a hard limit of
        // 60 days so a broken/full cloud folder can't fill the phone.
        if let archived = Store.rawArchivedThrough {
            let hardLimit = Int(Date().timeIntervalSince1970) - 60 * 86_400
            cutoff = min(cutoff, max(archived, hardLimit))
        }
        queue.sync {
            run("DELETE FROM raw_chunks WHERE end < ?", [cutoff])
            run("DELETE FROM live_hr WHERE unix < ?", [cutoff])
            exec("PRAGMA wal_checkpoint(TRUNCATE)")
            exec("VACUUM")                       // actually give the space back to the phone
            exec("PRAGMA wal_checkpoint(TRUNCATE)")
        }
        return fileSize()
    }

    /// End (unix s) of the raw data already archived to the backup folder; nil when no backup folder is set.
    static var rawArchivedThrough: Int? {
        guard UserDefaults.standard.data(forKey: "backup.bookmark") != nil else { return nil }
        return UserDefaults.standard.object(forKey: "backup.rawThrough") as? Int ?? 0
    }

    /// Compressed raw chunks that start in [from, to), oldest first: (start, end, frame count, zlib blob).
    func rawChunks(from: Int, to: Int) -> [(start: Int, end: Int, n: Int, data: [UInt8])] {
        queue.sync {
            rows("SELECT start, end, n, data FROM raw_chunks WHERE start >= ? AND start < ? ORDER BY start", [from, to]) {
                (Int(sqlite3_column_int64($0, 0)), Int(sqlite3_column_int64($0, 1)), Int(sqlite3_column_int64($0, 2)),
                 Store.blob($0, 3))
            }
        }
    }

    /// Oldest raw data still on the phone (unix s), if any.
    func oldestRaw() -> Int? {
        queue.sync { rows("SELECT MIN(start) FROM raw_chunks WHERE start IS NOT NULL") { s -> Int? in
            sqlite3_column_type(s, 0) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(s, 0)) }.first ?? nil }
    }

    func fileSize() -> Int64 {
        let paths = [url.path, url.path + "-wal"]
        return paths.reduce(Int64(0)) { sum, p in
            sum + ((try? FileManager.default.attributesOfItem(atPath: p)[.size] as? Int64) ?? 0)
        }
    }

    // MARK: backup

    /// Writes a consistent, compacted copy of the whole database to `dest` (replaced if it exists) with
    /// `VACUUM INTO`. It uses its own short-lived connection: in WAL mode that reads one snapshot while the app keeps
    /// writing, so the store queue (and the Bluetooth sync that writes through it) is never blocked.
    /// Returns nil on success, otherwise SQLite's error message.
    func backup(to dest: URL) -> String? {
        try? FileManager.default.removeItem(at: dest)          // VACUUM INTO refuses to overwrite a file
        var conn: OpaquePointer?
        defer { sqlite3_close(conn) }
        guard sqlite3_open_v2(url.path, &conn, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            return conn.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open the database"
        }
        sqlite3_busy_timeout(conn, 10_000)
        let path = dest.path.replacingOccurrences(of: "'", with: "''")
        guard sqlite3_exec(conn, "VACUUM INTO '\(path)'", nil, nil, nil) == SQLITE_OK else {
            return String(cString: sqlite3_errmsg(conn))
        }
        return nil
    }
}
