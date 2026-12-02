import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject var link: BandLink
    @EnvironmentObject var engine: Engine
    @State private var profile = Profile.current
    @State private var rawDays = Settings.rawRetentionDays
    @State private var importing = false
    @State private var message = ""
    @State private var size: Int64 = Store.shared.fileSize()

    var body: some View {
        NavigationStack {
            Form {
                Section("Band") {
                    LabeledContent("Status", value: link.status.rawValue)
                    LabeledContent("Data channel", value: link.dataChannel ? "Open" : "Closed")
                    if link.historyLocked {
                        Text("The band is not releasing stored data (WHOOP token lock). Keep the app connected overnight: it records live heart rate and beat-to-beat data instead.")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                    Button("Sync now") { link.syncNow() }
                    NavigationLink("Alarm") { AlarmView() }
                    NavigationLink("Breathing, alerts & timer") { BandFeaturesView() }
                    NavigationLink("Backup") { BackupView() }
                    NavigationLink("Pair a band") { PairingHelp() }
                    NavigationLink("Connection log") { LogView() }
                }
                Section("You") {
                    DatePicker("Birthday", selection: $profile.birthDate, displayedComponents: .date)
                    Picker("Sex", selection: $profile.isMale) { Text("Male").tag(true); Text("Female").tag(false) }
                    Stepper(String(format: "Height %.1f cm", profile.heightCm), value: $profile.heightCm, in: 120...230, step: 0.5)
                    Stepper(String(format: "Weight %.1f kg (%.0f lb)", profile.weightKg, profile.weightKg * 2.20462),
                            value: $profile.weightKg, in: 35...250, step: 0.5)
                }
                .onChange(of: profile) { _, p in Profile.current = p }
                Section {
                    Stepper("Keep raw data \(rawDays) days", value: $rawDays, in: 3...60, step: 1)
                        .onChange(of: rawDays) { _, d in Settings.rawRetentionDays = d }
                    LabeledContent("On this phone", value: ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                    Button("Free up space now") {
                        DispatchQueue.global(qos: .userInitiated).async {
                            let after = Store.shared.prune(keepDays: rawDays)
                            DispatchQueue.main.async { size = after }
                        }
                    }
                    ShareLink("Export database", item: Store.shared.url)
                } header: { Text("Storage") } footer: {
                    Text("Raw second-by-second data is stored compressed (about 3 MB a day) and removed after this many days. Nightly results, trends and check-ins are kept forever (a few KB a day).")
                }
                Section {
                    Button("Import WHOOP export (physiological_cycles.csv)") { importing = true }
                    LabeledContent("Imported days", value: "\(engine.whoopDays.count)")
                    Button("Recompute all nights") { engine.recompute(days: rawDays) }
                    if !message.isEmpty { Text(message).font(.footnote).foregroundStyle(.secondary) }
                } header: { Text("History") }
            }
            .navigationTitle("More")
            .fileImporter(isPresented: $importing, allowedContentTypes: [.commaSeparatedText, .plainText, .data]) { result in
                guard case let .success(url) = result else { return }
                let ok = url.startAccessingSecurityScopedResource()
                defer { if ok { url.stopAccessingSecurityScopedResource() } }
                let days = WhoopImport.cycles(from: url)
                Store.shared.saveWhoopDays(days)
                engine.reloadWhoop()
                message = "Imported \(days.count) days"
            }
            .onAppear { size = Store.shared.fileSize() }
        }
    }
}

struct PairingHelp: View {
    @EnvironmentObject var link: BandLink
    var body: some View {
        List {
            Text("The band keeps one pairing at a time. To pair it with this phone:")
            Text("1. Close the WHOOP app (swipe it away) and keep it closed.")
            Text("2. Take the band off your wrist, wait for the green lights to go out.")
            Text("3. Tap the top of the band firmly 10–20 times until it flashes blue.")
            Text("4. Tap the button below and accept the iPhone's pairing request.")
            Button("Search and pair") { link.forgetBand() }
        }
        .navigationTitle("Pair a band")
    }
}

struct LogView: View {
    @EnvironmentObject var link: BandLink
    var body: some View {
        List(link.log.reversed(), id: \.self) { Text($0).font(.caption.monospaced()) }
            .navigationTitle("Log")
    }
}

/// Reads WHOOP's physiological_cycles.csv in any app language: columns are taken by position.
enum WhoopImport {
    static func cycles(from url: URL) -> [WhoopDay] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let rows = parse(text)
        guard rows.count > 1, rows[0].count >= 26 else { return [] }
        return rows.dropFirst().compactMap { r -> WhoopDay? in
            guard r.count >= 26, r[0].count >= 10 else { return nil }
            func d(_ i: Int) -> Double? { Double(r[i].replacingOccurrences(of: ",", with: ".")) }
            // day = the morning the recovery belongs to (wake time when present, else cycle start)
            let day = String((r[13].isEmpty ? r[0] : r[13]).prefix(10))
            return WhoopDay(day: day, recovery: d(3), hrv: d(5), rhr: d(4), sleepPerformance: d(14),
                            asleepMin: d(16), strain: d(8), calories: d(9))
        }
    }

    /// Minimal RFC 4180 CSV parser (quotes, escaped quotes, CRLF).
    static func parse(_ text: String) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], field = "", inQuotes = false
        var it = text.unicodeScalars.makeIterator()
        var pending: Unicode.Scalar? = nil
        while let c = pending ?? it.next() {
            pending = nil
            if inQuotes {
                if c == "\"" {
                    if let n = it.next() {
                        if n == "\"" { field.unicodeScalars.append("\"") } else { inQuotes = false; pending = n }
                    } else { inQuotes = false }
                } else { field.unicodeScalars.append(c) }
            } else {
                switch c {
                case "\"": inQuotes = true
                case ",": row.append(field); field = ""
                case "\n": row.append(field); rows.append(row); row = []; field = ""
                case "\r": break
                default: field.unicodeScalars.append(c)
                }
            }
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        if var first = rows.first?.first, first.hasPrefix("\u{FEFF}") { first.removeFirst(); rows[0][0] = first }
        return rows
    }
}
