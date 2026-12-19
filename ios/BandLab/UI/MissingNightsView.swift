import SwiftUI

/// More › "Missing nights": what the app has saved per day, and reading the last days off the band again.
struct MissingNightsView: View {
    @EnvironmentObject var link: BandLink
    @State private var days: [Engine.StoredDay] = []
    @State private var span = ""
    @State private var loading = false

    var body: some View {
        List {
            Section {
                ForEach([1, 2, 5], id: \.self) { n in
                    Button("Read the last \(n == 1 ? "day" : "\(n) days") again") { link.rereadFromBand(days: n) }
                        .disabled(!link.dataChannel || link.rereading)
                }
                if link.rereading {
                    Text(link.syncNote).font(.footnote)
                    Button("Stop", role: .destructive) { link.stopReread() }
                }
                if !link.rereadNote.isEmpty { Text(link.rereadNote).font(.footnote).foregroundStyle(.secondary) }
            } header: { Text("Read from the band again") } footer: {
                Text("The band keeps about 3 weeks of data, also after it has synced. Keep the phone next to the band with the app open. Nothing is erased, and seconds the app already has are not counted twice. Time when the band was dead or off can't be recovered.")
            }
            .listRowBackground(Theme.card)
            Section {
                if loading { ProgressView() }
                ForEach(days) { d in
                    HStack {
                        Text(d.start.formatted(.dateTime.weekday(.abbreviated).month().day()))
                        Spacer()
                        Text(String(format: "%.1f h saved · %.1f h asleep", d.hours, d.sleepHours))
                            .font(.footnote).foregroundStyle(d.hours < 1 ? Theme.yellow : .secondary).monospacedDigit()
                    }
                }
                if !span.isEmpty { Text(span).font(.footnote).foregroundStyle(.secondary) }
                if let off = link.clockOffsetShown {
                    Text(abs(off) < 120 ? "Band clock: correct" : "Band clock is \(Self.length(abs(off))) \(off < 0 ? "behind" : "ahead")")
                        .font(.footnote).foregroundStyle(abs(off) < 120 ? Color.secondary : Theme.yellow)
                }
                Text(link.notRecording ? "⚠️ The band is worn but isn't saving data" : lastSaved).font(.footnote).foregroundStyle(.secondary)
                if !link.clockNote.isEmpty { Text(link.clockNote).font(.footnote) }
                Button("Set band clock to this phone's time") { link.setClockNow() }.disabled(!link.dataChannel)
                Button("Check again") { load() }.disabled(loading)
            } header: { Text("Saved on this phone") } footer: {
                Text("Midnight to midnight. “Asleep” is what the band itself marked as sleep. If the band’s battery runs flat its clock stops, and it saves nothing until the clock is set again: the app now does that by itself when it connects.")
            }
            .listRowBackground(Theme.card)
        }
        .screenBackground()
        .navigationTitle("Missing nights")
        .onAppear { load() }
        .onChange(of: link.rereading) { _, busy in if !busy { load() } }
    }

    private var lastSaved: String {
        let u = UserDefaults.standard.integer(forKey: "lastBandRecord")
        guard u > 0 else { return "Nothing read from the band yet with this version" }
        return "Newest second saved by the band: " + Date(timeIntervalSince1970: TimeInterval(u)).formatted(date: .abbreviated, time: .shortened)
    }

    private static func length(_ s: Int) -> String {
        s >= 86_400 ? String(format: "%.1f days", Double(s) / 86_400) : s >= 3600 ? String(format: "%.1f h", Double(s) / 3600) : "\(s / 60) min"
    }

    private func load() {
        guard !loading else { return }
        loading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let d = Engine.storedDays(7)
            var text = ""
            if let s = Store.shared.recordSpan() {
                let f = { (u: Int) in Date(timeIntervalSince1970: TimeInterval(u)).formatted(date: .abbreviated, time: .shortened) }
                text = "All saved band data: \(f(s.0)) to \(f(s.1))"
            }
            DispatchQueue.main.async { days = d; span = text; loading = false }
        }
    }
}
