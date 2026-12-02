import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Local SQLite store. Raw band records are kept for `rawRetentionDays`; nightly summaries, live heart-rate
/// minutes and check-ins are kept forever (they are tiny). All access goes through one serial queue.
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
        CREATE TABLE IF NOT EXISTS records (layout INTEGER, unix INTEGER, subsec INTEGER, raw BLOB,
            PRIMARY KEY (layout, unix, subsec));
        CREATE TABLE IF NOT EXISTS live_hr (unix INTEGER PRIMARY KEY, hr INTEGER, rr TEXT, source TEXT);
        CREATE TABLE IF NOT EXISTS events (unix INTEGER, name TEXT, PRIMARY KEY (unix, name));
        CREATE TABLE IF NOT EXISTS nights (onset INTEGER PRIMARY KEY, json TEXT);
        CREATE TABLE IF NOT EXISTS checkins (day TEXT PRIMARY KEY, json TEXT);
        CREATE TABLE IF NOT EXISTS whoop_days (day TEXT PRIMARY KEY, json TEXT);
        """)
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

    // MARK: records (raw history frames)

    /// Writes a batch of raw record frames in one transaction. Called BEFORE a history chunk is acknowledged.
    func saveRecords(_ batch: [(layout: UInt8, unix: UInt32, subsec: UInt16, raw: [UInt8])]) {
        guard !batch.isEmpty else { return }
        queue.sync {
            exec("BEGIN")
            let stmt = prepare("INSERT OR IGNORE INTO records VALUES (?,?,?,?)")
            for r in batch {
                sqlite3_reset(stmt)
                bind(stmt, [Int(r.layout), r.unix, Int(r.subsec), r.raw])
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
            exec("COMMIT")
        }
    }

    func rawRecords(layout: UInt8, from: Int, to: Int) -> [[UInt8]] {
        queue.sync {
            rows("SELECT raw FROM records WHERE layout = ? AND unix BETWEEN ? AND ? ORDER BY unix",
                 [Int(layout), from, to]) { Store.blob($0, 0) }
        }
    }

    func recordSpan() -> (Int, Int, Int)? {
        queue.sync {
            rows("SELECT MIN(unix), MAX(unix), COUNT(*) FROM records WHERE layout = 18") {
                (Int(sqlite3_column_int64($0, 0)), Int(sqlite3_column_int64($0, 1)), Int(sqlite3_column_int64($0, 2)))
            }.first.flatMap { $0.2 > 0 ? $0 : nil }
        }
    }

    // MARK: live heart rate (standard heart-rate service or the band's own live stream)

    func saveLive(unix: Int, hr: Int, rr: [Int], source: String) {
        queue.async {
            self.run("INSERT OR REPLACE INTO live_hr VALUES (?,?,?,?)",
                     [unix, hr, rr.map(String.init).joined(separator: ","), source])
        }
    }

    func liveHR(from: Int, to: Int) -> [(unix: Int, hr: Int, rr: [Int])] {
        queue.sync {
            rows("SELECT unix, hr, rr FROM live_hr WHERE unix BETWEEN ? AND ? ORDER BY unix", [from, to]) { s in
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

    // MARK: housekeeping

    /// Deletes raw records and live seconds older than `days`; summaries stay. Returns the file size afterwards.
    @discardableResult
    func prune(keepDays days: Int) -> Int64 {
        let cutoff = Int(Date().timeIntervalSince1970) - days * 86_400
        queue.sync {
            run("DELETE FROM records WHERE unix < ?", [cutoff])
            run("DELETE FROM live_hr WHERE unix < ?", [cutoff])
            exec("PRAGMA wal_checkpoint(TRUNCATE)")
        }
        return fileSize()
    }

    func fileSize() -> Int64 {
        let paths = [url.path, url.path + "-wal"]
        return paths.reduce(Int64(0)) { sum, p in
            sum + ((try? FileManager.default.attributesOfItem(atPath: p)[.size] as? Int64) ?? 0)
        }
    }
}
