import SwiftUI

struct AlarmView: View {
    @EnvironmentObject var link: BandLink
    @State private var alarm = AlarmConfig.current

    private var time: Binding<Date> {
        Binding(get: { Calendar.current.date(bySettingHour: alarm.hour, minute: alarm.minute, second: 0, of: Date()) ?? Date() },
                set: { d in
                    let c = Calendar.current.dateComponents([.hour, .minute], from: d)
                    alarm.hour = c.hour ?? 7; alarm.minute = c.minute ?? 0
                })
    }

    var body: some View {
        Form {
            Section {
                Toggle("Band alarm", isOn: $alarm.enabled).font(.headline)
                DatePicker("Wake up at", selection: time, displayedComponents: .hourAndMinute)
                    .disabled(!alarm.enabled)
                HStack(spacing: 6) {
                    ForEach(1...7, id: \.self) { d in
                        let on = alarm.weekdays.contains(d)
                        Text(Calendar.current.veryShortWeekdaySymbols[d - 1])
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 34)
                            .background(on ? Theme.accent : Theme.line, in: Circle())
                            .foregroundStyle(on ? .white : .secondary)
                            .onTapGesture { if on { alarm.weekdays.remove(d) } else { alarm.weekdays.insert(d) } }
                    }
                }
                .disabled(!alarm.enabled)
            } footer: {
                Text(link.alarmNote.isEmpty ? "The band vibrates on your wrist by itself, even if your phone is off or across the room."
                                            : link.alarmNote)
            }

            Section("Vibration") {
                Picker("Pattern", selection: $alarm.style) {
                    ForEach(AlarmConfig.Style.allCases) { Text($0.name).tag($0) }
                }
                Picker("Strength", selection: $alarm.strength) {
                    ForEach(AlarmConfig.Strength.allCases) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented)
                Stepper("Ring for \(alarm.durationSeconds) s", value: $alarm.durationSeconds, in: 10...120, step: 5)
                PatternPreview(effects: alarm.effects)
            }

            Section {
                Button { link.testAlarm(alarm) } label: { Label("Test this vibration on the band", systemImage: "waveform") }
                Button { link.testFullAlarm(alarm) } label: { Label("Ring the full alarm now", systemImage: "alarm") }
                Button(role: .destructive) { link.stopVibration() } label: { Label("Stop vibrating", systemImage: "stop.circle") }
            } footer: {
                Text("The band confirms every alarm it accepts; the line under the alarm time shows what the band answered.")
            }
        }
        .navigationTitle("Alarm")
        .onChange(of: alarm) { _, a in
            AlarmConfig.current = a
            link.armAlarm(force: true)
        }
    }
}

/// A tiny picture of the pattern: bar height = intensity, gaps = pauses.
struct PatternPreview: View {
    let effects: [UInt8]

    private func level(_ e: UInt8) -> Double {
        switch e {
        case 1, 14, 15, 16, 47, 52: return 1.0
        case 2, 48, 54: return 0.75
        case 49, 55: return 0.6
        case 3, 50: return 0.4
        case 51: return 0.25
        default: return 0.5
        }
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(Array(effects.enumerated()), id: \.offset) { _, e in
                if e == 0 {
                    EmptyView()
                } else if e & 0x80 != 0 {
                    Color.clear.frame(width: CGFloat(Int(e & 0x7F)) / 2, height: 4)
                } else {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Theme.accent)
                        .frame(width: 14, height: 8 + 36 * level(e))
                }
            }
            Spacer()
        }
        .frame(height: 48)
        .accessibilityLabel("Vibration pattern preview")
    }
}
