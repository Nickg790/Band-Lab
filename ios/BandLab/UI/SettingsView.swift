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
    @State private var geminiKey = ""
    @State private var keySaved = false
    @State private var keyMsg = ""
    @State private var shareData = CoachChat.shareData

    private func saveKey() {
        let v = geminiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !v.isEmpty else { return }
        let ok = CoachKeychain.set(v)
        keySaved = ok
        geminiKey = ""
        keyMsg = ok ? "Saved — ask the coach anything." : "Couldn't save the key, try again."
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Daily") {
                    NavigationLink { JournalView(embedded: true) } label: { Label("Morning check-in", systemImage: "checklist") }
                }
                .listRowBackground(Theme.card)
                Section("Band") {
                    LabeledContent("Status", value: link.status.rawValue)
                    LabeledContent("Data channel", value: link.dataChannel ? "Open" : "Closed")
                    BatteryRow()
                    if link.historyLocked {
                        Text("The band is not releasing stored data (WHOOP token lock). Keep the app connected overnight: it records live heart rate and beat-to-beat data instead.")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                    Button("Sync now") { link.syncNow() }
                    NavigationLink("Alarm") { AlarmView() }
                    NavigationLink("Breathing, alerts & timer") { BandFeaturesView() }
                    NavigationLink("Forecast") { ForecastView() }
                    NavigationLink("Sex") { SexView() }
                    NavigationLink("Backup") { BackupView() }
                    NavigationLink("Missing nights") { MissingNightsView() }
                    NavigationLink("Pair a band") { PairingHelp() }
                    NavigationLink("Connection log") { LogView() }
                }
                .listRowBackground(Theme.card)
                Section("You") {
                    DatePicker("Birthday", selection: $profile.birthDate, displayedComponents: .date)
                    Picker("Sex", selection: $profile.isMale) { Text("Male").tag(true); Text("Female").tag(false) }
                    Stepper(String(format: "Height %.1f cm", profile.heightCm), value: $profile.heightCm, in: 120...230, step: 0.5)
                    Stepper(String(format: "Weight %.1f kg (%.0f lb)", profile.weightKg, profile.weightKg * 2.20462),
                            value: $profile.weightKg, in: 35...250, step: 0.5)
                }
                .listRowBackground(Theme.card)
                .onChange(of: profile) { _, p in Profile.current = p }
                Section {
                    NavigationLink { AskCoachView() } label: {
                        Label("Ask the coach", systemImage: "text.bubble")
                    }
                    SecureField(keySaved ? "Replace saved key" : "Paste your Gemini key", text: $geminiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(saveKey)
                    HStack {
                        Button(keySaved ? "Update key" : "Save key", action: saveKey)
                            .buttonStyle(.borderless)
                            .disabled(geminiKey.trimmingCharacters(in: .whitespaces).isEmpty)
                        if keySaved {
                            Spacer()
                            Button("Remove", role: .destructive) {
                                CoachKeychain.set(nil); geminiKey = ""; keySaved = false
                                keyMsg = "Key removed."
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    if !keyMsg.isEmpty { Text(keyMsg).font(.footnote).foregroundStyle(.secondary) }
                    Toggle("Let the coach see my data", isOn: $shareData)
                        .onChange(of: shareData) { _, v in CoachChat.shareData = v }
                } header: { Text("AI coach") } footer: {
                    Text("Ask training, food and recovery questions — and get Food-page macro estimates — powered by Google's Gemini. Get a free key at aistudio.google.com/apikey and paste it once; it's kept only on this phone (never in the app's code or your backups). Your questions go to Google. With \"Let the coach see my data\" on, a short summary of your recovery, sleep, food and training is sent too (never your name) so answers fit you — Google's free tier may use what's sent to improve its products, so switch it off to keep questions generic. Food estimates send only what you type or the meal photo you pick.")
                }
                .listRowBackground(Theme.card)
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
                .listRowBackground(Theme.card)
                Section {
                    Button("Import WHOOP export (physiological_cycles.csv or its folder)") { importing = true }
                    LabeledContent("Imported days", value: "\(engine.whoopDays.count)")
                    Button("Recompute all nights") { engine.recompute(days: rawDays) }
                    if !message.isEmpty { Text(message).font(.footnote).foregroundStyle(.secondary) }
                } header: { Text("History") } footer: {
                    Text("Your WHOOP history comes built into the app. Import is only needed for a newer WHOOP export.")
                }
                .listRowBackground(Theme.card)
            }
            .screenBackground()
            .navigationTitle("More")
            .fileImporter(isPresented: $importing, allowedContentTypes: [.commaSeparatedText, .plainText, .folder, .data]) { result in
                switch result {
                case .failure(let e): message = "Couldn't open it: \(e.localizedDescription)"
                case .success(let url):
                    message = "Reading…"
                    DispatchQueue.global(qos: .userInitiated).async {
                        let r = WhoopImport.load(url)
                        if !r.days.isEmpty { Store.shared.saveWhoopDays(r.days) }
                        DispatchQueue.main.async { engine.reloadWhoop(); message = r.message }
                    }
                }
            }
            .onAppear {
                size = Store.shared.fileSize()
                keySaved = CoachKeychain.get()?.isEmpty == false
            }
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
        .screenBackground()
        .navigationTitle("Pair a band")
    }
}

struct LogView: View {
    @EnvironmentObject var link: BandLink
    var body: some View {
        List(link.log.reversed(), id: \.self) { Text($0).font(.caption.monospaced()) }
            .screenBackground()
            .navigationTitle("Log")
    }
}

/// Reads WHOOP's physiological_cycles.csv in any app language: columns are taken by position.
enum WhoopImport {
    /// Reads a picked file or folder (cloud files are downloaded first) and says exactly what happened.
    static func load(_ picked: URL) -> (days: [WhoopDay], message: String) {
        let scoped = picked.startAccessingSecurityScopedResource()
        defer { if scoped { picked.stopAccessingSecurityScopedResource() } }
        var url = picked
        if (try? picked.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            let files = (try? FileManager.default.contentsOfDirectory(at: picked, includingPropertiesForKeys: nil)) ?? []
            guard let csv = files.first(where: { $0.lastPathComponent.lowercased() == "physiological_cycles.csv" })
            else { return ([], "That folder has no physiological_cycles.csv in it") }
            url = csv
        }
        if url.pathExtension.lowercased() == "zip" {
            return ([], "That's the zip — open it in Files first (tap it), then pick physiological_cycles.csv inside")
        }
        var data: Data?, readError: Error?
        var coordError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordError) { u in
            do { data = try Data(contentsOf: u) } catch { readError = error }
        }
        guard let data else {
            return ([], "Couldn't read the file: \(readError?.localizedDescription ?? coordError?.localizedDescription ?? "unknown error")")
        }
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16)
                ?? String(data: data, encoding: .isoLatin1) else { return ([], "The file isn't readable text") }
        let rows = parse(text)
        guard rows.count > 1 else { return ([], "The file is empty (\(data.count) bytes)") }
        guard rows[0].count >= 26 else {
            return ([], "This isn't physiological_cycles.csv (it has \(rows[0].count) columns, expected 26)")
        }
        let days = cycles(rows)
        return (days, days.isEmpty ? "No days found in the file" : "Imported \(days.count) days ✓")
    }

    static func cycles(_ rows: [[String]]) -> [WhoopDay] {
        rows.dropFirst().compactMap { r -> WhoopDay? in
            guard r.count >= 26, r[0].count >= 10 else { return nil }
            func d(_ i: Int) -> Double? { Double(r[i].replacingOccurrences(of: ",", with: ".")) }
            // day = the morning the recovery belongs to (wake time when present, else cycle start)
            let day = String((r[13].isEmpty ? r[0] : r[13]).prefix(10))
            return WhoopDay(day: day, recovery: d(3), hrv: d(5), rhr: d(4), sleepPerformance: d(14),
                            asleepMin: d(16), strain: d(8), calories: d(9),
                            skinTemp: d(6), spo2: d(7), maxHR: d(10), avgHR: d(11), respRate: d(15),
                            inBedMin: d(17), lightMin: d(18), deepMin: d(19), remMin: d(20), awakeMin: d(21))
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

/// Band battery with the learned drain rate: level, time left, and when it runs out.
struct BatteryRow: View {
    @ObservedObject private var watch = BatteryWatch.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Battery")
            Text(watch.summary).monospacedDigit().font(.footnote).foregroundStyle(.secondary)
            Text("You get a reminder during the day if it won't last through the night and your alarm.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}
