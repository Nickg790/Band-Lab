import Foundation

/// Band Lab is sideloaded with a free Apple ID, so iOS stops launching it 7 days after install. The exact moment is the
/// `ExpirationDate` in the app's own provisioning profile (`embedded.mobileprovision`, a signed CMS blob that contains
/// the profile as a plaintext XML plist). No profile (simulator, unsigned build) means no expiry warnings at all.
enum AppExpiry {
    static let date: Date? = readExpiry()

    private static let dayBeforeID = "expiry.dayBefore"
    private static let morningID = "expiry.morning"

    /// Banner text for the Today screen when 3 days or less remain; `lastDay` = under 24 h left (shown in red).
    static func banner(now: Date = Date()) -> (title: String, detail: String, lastDay: Bool)? {
        guard let end = date else { return nil }
        let left = end.timeIntervalSince(now)
        guard left <= 3 * 86400 else { return nil }
        let when = "Stops opening " + end.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()) + "."
        if left <= 0 {
            return ("Band Lab's install has expired — reinstall with iloader on the PC", "It won't open again until it's reinstalled.", true)
        }
        if left < 86400 {
            let hours = max(1, Int((left / 3600).rounded()))
            return ("Band Lab expires in \(hours) hour\(hours == 1 ? "" : "s") — reinstall with iloader on the PC", when, true)
        }
        let days = max(1, Int((left / 86400).rounded()))
        return ("Band Lab expires in \(days) day\(days == 1 ? "" : "s") — reinstall with iloader on the PC", when, false)
    }

    /// Reminders the day before (9:00) and the morning of expiry. Rescheduled on every launch, so a reinstall
    /// (new profile, new date) replaces the old ones.
    static func scheduleReminders() {
        guard let end = date else { Notifier.cancel([dayBeforeID, morningID]); return }
        let cal = Calendar.current
        let time = end.formatted(date: .omitted, time: .shortened)
        if let prev = cal.date(byAdding: .day, value: -1, to: end),
           let at = cal.date(bySettingHour: 9, minute: 0, second: 0, of: prev), at < end {
            Notifier.schedule(id: dayBeforeID, title: "Band Lab expires tomorrow",
                              body: "It stops opening tomorrow at \(time). Reinstall it with iloader on the PC before then.", at: at)
        }
        if let morning = cal.date(bySettingHour: 8, minute: 0, second: 0, of: end) {
            let at = morning < end ? morning : end.addingTimeInterval(-3600)
            Notifier.schedule(id: morningID, title: "Band Lab expires today",
                              body: "It stops opening at \(time). Reinstall it with iloader on the PC.", at: at)
        }
    }

    private static func readExpiry() -> Date? {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return nil }
        // The binary CMS wrapper decodes to replacement characters; the XML inside stays intact.
        let text = String(decoding: data, as: UTF8.self)
        if let start = text.range(of: "<?xml"),
           let end = text.range(of: "</plist>", range: start.lowerBound..<text.endIndex),
           let plist = try? PropertyListSerialization.propertyList(from: Data(text[start.lowerBound..<end.upperBound].utf8),
                                                                   format: nil) as? [String: Any],
           let d = plist["ExpirationDate"] as? Date {
            return d
        }
        // Fallback: find the key and the <date> after it by hand (ISO-8601, e.g. 2026-12-09T10:15:00Z).
        guard let key = text.range(of: "<key>ExpirationDate</key>"),
              let open = text.range(of: "<date>", range: key.upperBound..<text.endIndex),
              let close = text.range(of: "</date>", range: open.upperBound..<text.endIndex) else { return nil }
        let raw = text[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return ISO8601DateFormatter().date(from: raw)
    }
}
