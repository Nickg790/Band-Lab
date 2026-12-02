import SwiftUI

struct AlarmView: View {
    @EnvironmentObject var link: BandLink
    @ObservedObject private var wake = WakeGuard.shared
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

            if alarm.enabled { ReadinessSection(alarm: alarm) }

            Section("Vibration") {
                Picker("Pattern", selection: $alarm.style) {
                    ForEach(AlarmConfig.Style.allCases) { Text($0.name).tag($0) }
                }
                Picker("Strength", selection: $alarm.strength) {
                    ForEach(AlarmConfig.Strength.allCases) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented)
                Stepper("Ring for \(alarm.durationSeconds) s", value: $alarm.durationSeconds, in: 10...240, step: 10)
                PatternPreview(effects: alarm.effects)
            }

            Section {
                Button { link.testFullAlarm(alarm) } label: { Label("Ring the full alarm now", systemImage: "alarm") }
                Button { link.testAlarm(alarm) } label: { Label("Play a short sample", systemImage: "waveform") }
                Button(role: .destructive) { link.stopVibration() } label: { Label("Stop vibrating", systemImage: "stop.circle") }
            } footer: {
                Text("“Ring the full alarm now” plays exactly what you'll feel in the morning, for the full time. Double-tap the band to stop it early.")
            }

            Section {
                Toggle("Anti-snooze", isOn: $alarm.antiSnooze)
                if alarm.antiSnooze {
                    Stepper("Walk \(alarm.stepsToDismiss) steps to turn it off", value: $alarm.stepsToDismiss, in: 20...300, step: 10)
                    Toggle("Catch me falling back asleep", isOn: $alarm.relapseWatch)
                    if alarm.relapseWatch {
                        Stepper("Watch for \(alarm.watchMinutes) min after I'm up", value: $alarm.watchMinutes, in: 5...60, step: 5)
                    }
                }
            } header: { Text("Make sure I get up") } footer: {
                Text("After the alarm, the band re-buzzes about every minute and the iPhone backup alarms keep coming until the band counts \(alarm.stepsToDismiss) steps, or you solve the wake-up check. Double-tap the band to pause it for 1 minute. Stopping a phone alarm doesn't count."
                     + (alarm.relapseWatch ? " Once you're up, the band watches for \(alarm.watchMinutes) min: if you lie back down and go still, everything starts again." : ""))
            }

            Section {
                Toggle("iPhone backup alarms", isOn: $alarm.phoneBackup)
                if alarm.phoneBackup {
                    if wake.phoneBackupAvailable {
                        Button("Allow iPhone alarms") { wake.requestPhoneAlarmPermission() }
                    }
                    if !wake.phoneBackupNote.isEmpty { Text(wake.phoneBackupNote).font(.footnote) }
                }
            } header: { Text("Backup") } footer: {
                Text("Real iPhone alarms (like the Clock app) at +2, +6, +10, +15, +20 and +30 minutes. They ring even on silent and in Focus, and only while you haven't proven you're up. If the band or Bluetooth ever fails, these still wake you.")
            }
        }
        .navigationTitle("Alarm")
        .onChange(of: alarm) { _, a in
            AlarmConfig.current = a
            link.armAlarm(force: true)
        }
    }
}

/// A checklist for tonight: everything that has to be true for the morning alarm to work.
struct ReadinessSection: View {
    @EnvironmentObject var link: BandLink
    @ObservedObject private var wake = WakeGuard.shared
    let alarm: AlarmConfig

    var body: some View {
        Section("Ready for the morning?") {
            check("Band connected", link.dataChannel)
            check("Alarm confirmed by the band", link.alarmNote.contains("✓"))
            check("Band battery \(link.battery.map { "\($0)%" } ?? "unknown")", (link.battery ?? 0) >= 25,
                  fix: "Charge the band before bed (wear the battery pack).")
            if alarm.phoneBackup {
                check("iPhone backup alarms set", wake.phoneBackupNote.contains("✓"), fix: "Tap “Allow iPhone alarms” below.")
            }
            Text("Keep Band Lab open in the background overnight (don't swipe it away) so anti-snooze can keep buzzing.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func check(_ text: String, _ ok: Bool, fix: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(text, systemImage: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(ok ? Theme.green : Theme.yellow)
            if !ok, let fix { Text(fix).font(.caption).foregroundStyle(.secondary) }
        }
    }
}

/// A tiny picture of the pattern: bar height = intensity, gaps = pauses.
struct PatternPreview: View {
    let effects: [UInt8]

    private func level(_ e: UInt8) -> Double {
        switch e {
        case 15, 16, 47: return 1.0
        case 48: return 0.8
        case 49: return 0.6
        case 50: return 0.4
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
                        .frame(width: e == 15 || e == 16 ? 30 : 14, height: 8 + 36 * level(e))
                }
            }
            Spacer()
        }
        .frame(height: 48)
        .accessibilityLabel("Vibration pattern preview")
    }
}

/// Full-screen wake-up check shown while the alarm is ringing.
struct WakeUpView: View {
    @ObservedObject private var wake = WakeGuard.shared
    @State private var problems: [(Int, Int)] = (0..<3).map { _ in (Int.random(in: 12...79), Int.random(in: 12...79)) }
    @State private var index = 0
    @State private var answer = ""
    @State private var wrong = false

    var body: some View {
        let target = AlarmConfig.current.stepsToDismiss
        VStack(spacing: 22) {
            Spacer()
            Text("Good morning").font(.largeTitle.weight(.bold))
            Text("Get up and walk — the alarms stop at \(target) steps.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            if wake.pausedUntil > Date() {
                Text("Paused by double-tap until " + wake.pausedUntil.formatted(date: .omitted, time: .shortened))
                    .font(.footnote).foregroundStyle(Theme.yellow)
            }
            ZStack {
                Circle().stroke(Theme.line, lineWidth: 12)
                Circle().trim(from: 0, to: CGFloat(min(1, Double(wake.stepsSinceAlarm) / Double(target))))
                    .stroke(Theme.green, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                VStack {
                    Text("\(wake.stepsSinceAlarm)").font(.system(size: 54, weight: .bold, design: .rounded)).monospacedDigit()
                    Text("of \(target) steps").foregroundStyle(.secondary)
                }
            }
            .frame(width: 200, height: 200)
            Divider().padding(.horizontal)
            Text("Or prove you're awake: \(index + 1) of 3").font(.headline)
            Text("\(problems[index].0) + \(problems[index].1) = ?").font(.system(size: 36, weight: .bold, design: .rounded))
            HStack {
                TextField("answer", text: $answer).keyboardType(.numberPad)
                    .font(.title2).padding(10).background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
                Button("Check") {
                    if Int(answer) == problems[index].0 + problems[index].1 {
                        answer = ""; wrong = false
                        if index == 2 { wake.confirmUp(reason: "wake-up check") } else { index += 1 }
                    } else {
                        wrong = true; answer = ""
                        problems[index] = (Int.random(in: 12...79), Int.random(in: 12...79))
                    }
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 40)
            if wrong { Text("Not quite — new problem").foregroundStyle(Theme.red) }
            Spacer()
        }
        .padding()
        .background(Color.black.ignoresSafeArea())
    }
}
