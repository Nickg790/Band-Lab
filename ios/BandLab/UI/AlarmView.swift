import SwiftUI

struct AlarmView: View {
    @EnvironmentObject var link: BandLink
    @ObservedObject private var wake = WakeGuard.shared
    @State private var alarm = AlarmConfig.current
    @AppStorage(BedtimeCheck.enabledKey) private var bedtimeOn = true
    @AppStorage(BedtimeCheck.minuteKey) private var bedtimeMinute = BedtimeCheck.defaultMinute

    private var time: Binding<Date> {
        Binding(get: { Calendar.current.date(bySettingHour: alarm.hour, minute: alarm.minute, second: 0, of: Date()) ?? Date() },
                set: { d in
                    let c = Calendar.current.dateComponents([.hour, .minute], from: d)
                    alarm.hour = c.hour ?? 7; alarm.minute = c.minute ?? 0
                })
    }

    private var bedtime: Binding<Date> {
        Binding(get: { Calendar.current.date(bySettingHour: bedtimeMinute / 60, minute: bedtimeMinute % 60, second: 0, of: Date()) ?? Date() },
                set: { d in
                    let c = Calendar.current.dateComponents([.hour, .minute], from: d)
                    bedtimeMinute = (c.hour ?? 22) * 60 + (c.minute ?? 0)
                })
    }

    private var rehearsing: Bool { wake.rehearsal?.running == true }

    var body: some View {
        Form {
            Section { NavigationLink { AlarmCheckView() } label: { Label("Alarm check — see exactly what's armed", systemImage: "checklist.checked") } }
            ExtraAlarmSection()
            // 1. Alarm: on, time, days
            Section {
                Toggle("Band alarm", isOn: $alarm.enabled).font(.headline)
                DatePicker("Wake up at", selection: time, displayedComponents: .hourAndMinute)
                    .disabled(!alarm.enabled)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        ForEach(1...7, id: \.self) { d in
                            let on = alarm.weekdays.contains(d)
                            Text(Calendar.current.veryShortWeekdaySymbols[d - 1])
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 34)
                                .background(on ? Theme.accent : Theme.line, in: Circle())
                                .foregroundStyle(on ? .white : .secondary)
                                .onTapGesture {
                                    // At least one day stays on, so the alarm can never be "on" but never ring.
                                    if on { if alarm.weekdays.count > 1 { alarm.weekdays.remove(d) } } else { alarm.weekdays.insert(d) }
                                }
                        }
                    }
                    caption("Tap the days it should ring. At least one day stays on.")
                }
                .disabled(!alarm.enabled)
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Re-arm automatically", isOn: $alarm.autoRearm)
                    caption(alarm.autoRearm
                            ? "Checks the band every 10 minutes (every minute in the last half hour) and puts the alarm back if the band ever drops it." + (link.lastAutoRearm.map { " Last re-armed: " + $0.formatted(date: .abbreviated, time: .shortened) + "." } ?? "")
                            : "Off: the app only warns you if the band drops the alarm.")
                }
                .disabled(!alarm.enabled)
            } footer: {
                Text(link.alarmNote.isEmpty ? "The band vibrates on your wrist by itself, even if your phone is off or across the room."
                                            : link.alarmNote)
            }

            // 2. Your morning, in plain words
            if alarm.enabled {
                MorningPlan(alarm: alarm, phoneAlarms: wake.phoneBackupAvailable,
                            bedtime: bedtimeOn ? bedtimeMinute : nil)
            }

            // 3. Wake-up style
            Section {
                Picker("Pattern", selection: $alarm.style) {
                    ForEach(AlarmConfig.Style.allCases) { Text($0.name).tag($0) }
                }
                Picker("Strength", selection: $alarm.strength) {
                    ForEach(AlarmConfig.Strength.allCases) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented)
                PatternPreview(effects: alarm.effects)
                VStack(alignment: .leading, spacing: 4) {
                    Stepper("Ring for \(alarm.durationSeconds) s", value: $alarm.durationSeconds,
                            in: AlarmConfig.durationRange, step: 10)
                    caption("How long the band vibrates at the alarm time. Anti-snooze takes over afterwards, whatever the length.")
                }
                Button { link.testFullAlarm(alarm) } label: { Label("Ring the full alarm now", systemImage: "alarm") }
                    .disabled(rehearsing)
                Button { link.testAlarm(alarm) } label: { Label("Play a short sample", systemImage: "waveform") }
                    .disabled(rehearsing)
                Button(role: .destructive) {
                    if rehearsing { link.stopBuzz() } else { link.stopVibration() }
                } label: { Label("Stop vibrating", systemImage: "stop.circle") }
            } header: { Text("Wake-up style") } footer: {
                Text("“Ring the full alarm now” plays exactly what you'll feel in the morning, for the full time. Double-tap the band to stop a test early.")
            }

            // 4. Make sure I get up / stay up
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Anti-snooze", isOn: $alarm.antiSnooze)
                    caption(alarm.antiSnooze
                            ? "On: the alarm keeps coming back until the band counts your steps."
                            : "Off: the band rings once for \(alarm.durationSeconds) s and that's it.")
                }
                if alarm.antiSnooze {
                    VStack(alignment: .leading, spacing: 4) {
                        Stepper("Walk \(alarm.stepsToDismiss) steps to turn it off", value: $alarm.stepsToDismiss,
                                in: AlarmConfig.stepsRange, step: 10)
                        caption("Steps are counted by the band from the moment the alarm starts. There's no button to dismiss it.")
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle("Make sure I stay up", isOn: $alarm.relapseWatch)
                        caption("For \(alarm.watchMinutes) minutes after you're up, if you're still for 5 minutes like lying in bed, the alarm comes back — sitting and moving around is fine.")
                    }
                    if alarm.relapseWatch {
                        VStack(alignment: .leading, spacing: 4) {
                            Stepper("Check for \(alarm.watchMinutes) min after I'm up", value: $alarm.watchMinutes,
                                    in: AlarmConfig.watchRange, step: 5)
                            caption("How long after reaching your steps lying still brings the alarm back.")
                        }
                    }
                }
            } header: { Text("Make sure I get up") } footer: {
                Text(alarm.antiSnooze
                     ? "After the alarm the band buzzes again about every minute until it counts \(alarm.stepsToDismiss) steps. Double-tap the band to pause it for 1 minute. Stopping an iPhone alarm doesn't count as up."
                     : "Without anti-snooze nothing checks that you got up.")
            }

            // Emergency off (only when there's a morning to turn off)
            if wake.canTurnOffThisMorning {
                Section {
                    EmergencyOff()
                } header: { Text("Emergency") } footer: {
                    Text("For sick days or if the step count isn't working. While the alarm is ringing it stays locked for the first \(WakeGuard.emergencyLockMinutes) minutes, then needs a \(Int(WakeGuard.emergencyHoldSeconds))-second hold — too much effort to do half-asleep. It stops everything for this morning only; tomorrow's alarm stays on.")
                }
            }

            // 5. Smart wake
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Smart wake", isOn: $alarm.smartWake)
                    caption("Wakes you in a lighter phase of sleep up to \(alarm.smartWindowMin) minutes BEFORE your alarm — never later; the alarm at your set time is the hard deadline.")
                }
                if alarm.smartWake {
                    VStack(alignment: .leading, spacing: 4) {
                        Stepper("Up to \(alarm.smartWindowMin) min early", value: $alarm.smartWindowMin,
                                in: AlarmConfig.smartWindowRange, step: 5)
                        caption("Starts watching at \(Self.clock(alarm, minus: alarm.smartWindowMin)) and ends at \(Self.clock(alarm, minus: 0)).")
                    }
                }
            } header: { Text("Smart wake") } footer: {
                Text("In that window the band syncs every minute and the app looks at the last few minutes: the band no longer reporting sleep, clearly more movement, or your heart rate up from the night's low. It's an estimate from your wrist, not a sleep-stage measurement. If there's no fresh data, the alarm simply rings at your set time. Keep Band Lab running in the background overnight.")
            }
            .disabled(!alarm.enabled)

            // 6. iPhone backup
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("iPhone backup alarms", isOn: $alarm.phoneBackup)
                    caption(alarm.phoneBackup
                            ? "Real iPhone alarms ring a few minutes after the band, even on silent, until you've walked your steps."
                            : "Off: only the band wakes you.")
                }
                if alarm.phoneBackup {
                    if wake.phoneBackupAvailable {
                        Button("Allow iPhone alarms") { wake.requestPhoneAlarmPermission() }
                    } else {
                        Text("Needs iOS 26 or later on this iPhone.").font(.footnote).foregroundStyle(Theme.yellow)
                    }
                    if !wake.phoneBackupNote.isEmpty { Text(wake.phoneBackupNote).font(.footnote) }
                }
            } header: { Text("iPhone backup") } footer: {
                Text(alarm.antiSnooze
                     ? "Like the Clock app, at +2, +6, +10, +15, +20, +25, +30, +40, +50, +60, +75 and +90 minutes after your set time. They ring even on silent and in Focus, and only while you haven't walked your steps. If the band or Bluetooth ever fails, these still wake you."
                     : "One iPhone alarm 2 minutes after the band, even on silent and in Focus.")
            }

            // 7. Bedtime check
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Bedtime check", isOn: $bedtimeOn)
                    caption("The night before an alarm, your iPhone tells you if the band can't be reached, the alarm isn't confirmed or the battery is low — so you find out at night, not at wake-up time.")
                }
                if bedtimeOn {
                    DatePicker("Check at", selection: bedtime, displayedComponents: .hourAndMinute)
                }
                if alarm.enabled { ReadinessRows(alarm: alarm) }
            } header: { Text("Bedtime check") } footer: {
                Text("If Band Lab hears nothing from the band around the check time (app closed, band out of range, Bluetooth off), you still get a warning.")
            }

            // 8. Rehearse a morning
            RehearsalSection(alarm: alarm)
        }
        .navigationTitle("Alarm")
        .onAppear { WakeGuard.shared.requestMotionPermission() }
        .onChange(of: alarm) { _, a in
            AlarmConfig.current = a
            link.armAlarm(force: true)
            BedtimeCheck.shared.refresh()
        }
        .onChange(of: bedtimeOn) { _, _ in BedtimeCheck.shared.refresh() }
        .onChange(of: bedtimeMinute) { _, _ in BedtimeCheck.shared.refresh() }
    }

    private func caption(_ s: String) -> some View {
        Text(s).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    /// The alarm time minus some minutes, as a clock time ("6:40").
    static func clock(_ a: AlarmConfig, minus minutes: Int) -> String {
        let base = Calendar.current.date(bySettingHour: a.hour, minute: a.minute, second: 0, of: Date()) ?? Date()
        return base.addingTimeInterval(TimeInterval(-minutes * 60)).formatted(date: .omitted, time: .shortened)
    }
}

/// "Your morning": what will happen, in plain sentences, generated from the current settings.
struct MorningPlan: View {
    let alarm: AlarmConfig
    let phoneAlarms: Bool
    let bedtime: Int?                     // bedtime check minute of day, nil = off

    private struct Line: Identifiable {
        let id = UUID()
        let when: String
        let text: String
    }

    private func at(_ minutes: Int) -> String {
        let base = Calendar.current.date(bySettingHour: alarm.hour, minute: alarm.minute, second: 0, of: Date()) ?? Date()
        return base.addingTimeInterval(TimeInterval(minutes * 60)).formatted(date: .omitted, time: .shortened)
    }

    private var lines: [Line] {
        var out: [Line] = []
        let set = at(0)
        if let b = bedtime {
            let t = (Calendar.current.date(bySettingHour: b / 60, minute: b % 60, second: 0, of: Date()) ?? Date())
                .formatted(date: .omitted, time: .shortened)
            out.append(Line(when: "\(t) the night before",
                            text: "Bedtime check: you're warned if the band can't be reached, the alarm isn't confirmed or the battery is under 25 %."))
        }
        if alarm.smartWake {
            out.append(Line(when: "\(at(-alarm.smartWindowMin))–\(set)",
                            text: "Smart wake: the band buzzes as soon as you seem to be in light sleep (never after \(set))."))
        }
        let strength = alarm.strength.name.lowercased()
        var band = "Band: \(alarm.style.name) pattern, \(strength), for \(alarm.durationSeconds) s."
        if alarm.antiSnooze { band += " Double-tap the band to pause it for 1 minute." }
        out.append(Line(when: set, text: band))
        let phoneOn = alarm.phoneBackup && phoneAlarms
        if alarm.antiSnooze {
            var t = "The band buzzes again about every minute"
            if phoneOn {
                t += "; iPhone alarms ring at " + WakeGuard.backupOffsetsMin.map { at($0) }.joined(separator: ", ") + " (even on silent)"
            }
            t += "."
            if alarm.smartWake && phoneOn { t += " If smart wake rings early, the iPhone alarms move earlier with it." }
            out.append(Line(when: "Until you walk \(alarm.stepsToDismiss) steps", text: t))
            var off = "Walk \(alarm.stepsToDismiss) steps (counted by the band)."
            if alarm.relapseWatch {
                off += " Then for \(alarm.watchMinutes) min: lying still for 5 min brings it back."
            }
            out.append(Line(when: "Turns off", text: off))
        } else {
            if phoneOn { out.append(Line(when: at(2), text: "One iPhone alarm rings (even on silent).")) }
            out.append(Line(when: "Turns off", text: "By itself after \(alarm.durationSeconds) s — nothing checks that you got up."))
        }
        if let next = alarm.nextFire() {
            out.append(Line(when: "Next alarm",
                            text: next.formatted(.dateTime.weekday(.wide).hour().minute())))
        }
        return out
    }

    var body: some View {
        Section("Your morning") {
            ForEach(lines) { l in
                VStack(alignment: .leading, spacing: 2) {
                    Text(l.when).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
                    Text(l.text).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 2)
            }
        }
    }
}

/// A checklist for tonight: everything that has to be true for the morning alarm to work.
struct ReadinessRows: View {
    @EnvironmentObject var link: BandLink
    @ObservedObject private var wake = WakeGuard.shared
    let alarm: AlarmConfig

    var body: some View {
        Group {
            check("Band connected", link.dataChannel, fix: "Open Band Lab near the band.")
            check("Alarm confirmed by the band", link.alarmNote.contains("✓"), fix: "Keep the band close so the alarm can be set.")
            check("Band battery \(link.battery.map { "\($0)%" } ?? "unknown")", (link.battery ?? 0) >= 25,
                  fix: "Charge the band before bed (wear the battery pack).")
            if alarm.phoneBackup && wake.phoneBackupAvailable {
                check("iPhone backup alarms set", wake.phoneBackupNote.contains("✓"), fix: "Tap “Allow iPhone alarms” above.")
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

/// Emergency control: press and hold for 5 seconds to turn the alarm off for this morning.
struct HoldToTurnOff: View {
    var seconds: Double = 5
    var label: String? = nil
    let action: () -> Void
    @State private var holding = false

    var body: some View {
        ZStack(alignment: .leading) {
            GeometryReader { g in
                Capsule().fill(Theme.red.opacity(0.55))
                    .frame(width: holding ? g.size.width : 0)
            }
            Text(holding ? "Keep holding…" : (label ?? "Hold \(Int(seconds)) s to turn off for this morning"))
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
        }
        .frame(height: 46)
        .background(Theme.card, in: Capsule())
        .overlay(Capsule().stroke(Theme.red.opacity(0.7), lineWidth: 1))
        .contentShape(Capsule())
        .onLongPressGesture(minimumDuration: seconds, maximumDistance: 60, perform: {
            holding = false
            action()
        }, onPressingChanged: { pressing in
            withAnimation(pressing ? .linear(duration: seconds) : .easeOut(duration: 0.2)) { holding = pressing }
        })
        .accessibilityLabel("Emergency: turn the alarm off for this morning")
        .accessibilityAction { action() }
    }
}

/// "Rehearse a morning": starts the practice run and shows its live checklist and the summary.
struct RehearsalSection: View {
    @EnvironmentObject var link: BandLink
    @ObservedObject private var wake = WakeGuard.shared
    let alarm: AlarmConfig
    @State private var error: String?

    var body: some View {
        Section {
            if let r = wake.rehearsal {
                RehearsalChecklist(report: r, alarm: alarm, phase: wake.phase, steps: wake.stepsSinceAlarm)
                if r.running {
                    Button(role: .destructive) { wake.stopRehearsal() } label: { Label("Stop the rehearsal", systemImage: "stop.circle") }
                } else {
                    Text("Real alarm: " + (link.alarmNote.isEmpty ? "waiting for the band" : link.alarmNote))
                        .font(.footnote).foregroundStyle(link.alarmNote.contains("✓") ? Theme.green : Theme.yellow)
                }
            }
            if wake.rehearsal?.running != true {
                Button { error = wake.startRehearsal() } label: {
                    Label(wake.rehearsal == nil ? "Rehearse a morning (~10 min)" : "Rehearse again (~10 min)", systemImage: "play.circle")
                }
            }
            if let error { Text(error).font(.footnote).foregroundStyle(Theme.yellow) }
        } header: { Text("Rehearse a morning") } footer: {
            Text(footer)
        }
    }

    private var footer: String {
        var s = "The real sequence on a fast clock: the band rings in 90 s with your pattern, then "
        s += alarm.antiSnooze ? "walk \(alarm.stepsToDismiss) steps to turn it off" : "it rings once"
        if alarm.phoneBackup { s += ", iPhone backup alarms at +3 and +5 min" }
        if alarm.antiSnooze && alarm.relapseWatch { s += ", then a 5-min stay-up check (lying still for 2 min brings it back)" }
        s += ". Double-tapping the band is optional. Your real alarm is put back on the band afterwards."
        return s
    }
}

/// The live checklist / summary of a rehearsal.
struct RehearsalChecklist: View {
    let report: RehearsalReport
    let alarm: AlarmConfig
    let phase: WakeGuard.Phase
    let steps: Int

    private enum Mark { case done, pending, missing, optional, info }

    private func row(_ title: String, _ state: Mark, _ detail: String) -> some View {
        let icon: String
        let color: Color
        switch state {
        case .done: icon = "checkmark.circle.fill"; color = Theme.green
        case .pending: icon = "clock"; color = .secondary
        case .missing: icon = "exclamationmark.triangle.fill"; color = Theme.yellow
        case .optional: icon = "minus.circle"; color = .secondary
        case .info: icon = "info.circle"; color = .secondary
        }
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundStyle(color).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    private func t(_ d: Date) -> String { d.formatted(date: .omitted, time: .standard) }

    var body: some View {
        let done = !report.running
        let ringTime = t(report.fire)

        Group {
            if done, let outcome = report.outcome {
                Text("Rehearsal: \(outcome)").font(.headline)
            } else {
                Text("Rehearsal running — the band rings at \(ringTime)").font(.headline)
            }

            // Band alarm armed
            if report.bandArmed {
                row("Band alarm armed", .done, "for \(ringTime)")
            } else {
                row("Band alarm armed", done ? .missing : .pending,
                    done ? "the band didn't confirm it" : (report.bandNote.isEmpty ? "waiting for the band…" : report.bandNote))
            }

            // Band rang by itself
            if let rang = report.bandRang {
                row("Band rang by itself", .done, "at \(t(rang))")
            } else if done || Date() > report.fire.addingTimeInterval(120) {
                row("Band rang by itself", .info, "not observed — the app didn't see the band's alarm event (it may still have rung)")
            } else {
                row("Band rang by itself", .pending, "at \(ringTime)")
            }

            // iPhone backups
            if let n = report.backupsScheduled {
                row("iPhone backup alarms", n > 0 ? .done : (alarm.phoneBackup ? .missing : .optional),
                    n > 0 ? "\(n) set (\(report.backupsNote))" : report.backupsNote)
            } else {
                row("iPhone backup alarms", .pending, "setting them…")
            }

            // Double-tap (optional)
            if let tap = report.doubleTap {
                row("Double-tap pause", .done, report.doubleTapPaused ? "seen at \(t(tap)) — paused 1 min" : "seen at \(t(tap)) (before the buzzing, so nothing to pause)")
            } else {
                row("Double-tap pause", done ? .optional : .pending,
                    done ? "not tried (optional)" : "optional: double-tap the band while it buzzes")
            }

            // Steps
            if !alarm.antiSnooze {
                row("Steps to turn it off", .optional, "anti-snooze is off")
            } else if let up = report.upReason {
                row("Steps reached", .done, up)
            } else if case .ringing = phase, !done {
                row("Steps", .pending, "\(steps) of \(alarm.stepsToDismiss) — keep walking")
            } else {
                row("Steps", done ? .missing : .pending, done ? "not reached" : "counted from \(ringTime)")
            }

            // Stay-up check
            if let w = report.watch {
                row("Stay-up check", w.contains("✓") ? .done : .optional, w)
            } else if case let .watching(until) = phase, !done {
                row("Stay-up check", .pending, "running until \(t(until)) — lying still for 2 min brings the alarm back")
            } else if !(alarm.antiSnooze && alarm.relapseWatch) {
                row("Stay-up check", .optional, "off in settings")
            } else {
                row("Stay-up check", done ? .optional : .pending, done ? "didn't run (steps not reached)" : "starts after your steps")
            }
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


/// Full-screen wake-up view, shown while the alarm is ringing and during the stay-up check. Being up is decided by
/// the band's sensors only (steps); the only control is the press-and-hold emergency off.
struct WakeUpView: View {
    @ObservedObject private var wake = WakeGuard.shared

    var body: some View {
        let target = AlarmConfig.current.stepsToDismiss
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            VStack(spacing: 22) {
                if wake.rehearsal?.running == true {
                    Text("REHEARSAL").font(.caption.weight(.bold)).padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Theme.accent.opacity(0.3), in: Capsule())
                }
                Spacer()
                if case let .watching(until) = wake.phase {
                    stayUp(until: until, now: ctx.date)
                } else {
                    ringing(target: target, now: ctx.date)
                }
                Spacer()
                EmergencyOff(now: ctx.date)
                    .padding(.horizontal, 30)
                Text("Emergency only — sick day, or the step count isn't working.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding()
        }
        .background(Color.black.ignoresSafeArea())
    }

    private func ringing(target: Int, now: Date) -> some View {
        VStack(spacing: 22) {
            Text("Good morning").font(.largeTitle.weight(.bold))
            if let note = wake.smartWakeNote {
                Text(note).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            ZStack {
                Circle().stroke(Theme.line, lineWidth: 14)
                Circle().trim(from: 0, to: CGFloat(min(1, Double(wake.stepsSinceAlarm) / Double(max(1, target)))))
                    .stroke(Theme.green, style: StrokeStyle(lineWidth: 14, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                VStack {
                    Text("\(wake.stepsSinceAlarm)").font(.system(size: 64, weight: .bold, design: .rounded)).monospacedDigit()
                    Text("of \(target) steps").foregroundStyle(.secondary)
                }
            }
            .frame(width: 230, height: 230)
            Text("\(wake.stepsSinceAlarm) of \(target) steps — keep walking")
                .font(.headline)
            Text("Band \(wake.bandSteps) · iPhone \(wake.phoneSteps) — the higher one counts")
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            if wake.pausedUntil > now {
                Text("Paused by double-tap until " + wake.pausedUntil.formatted(date: .omitted, time: .shortened))
                    .font(.footnote).foregroundStyle(Theme.yellow)
            } else {
                Text("Tip: double-tap the band to pause the buzzing for 1 minute.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func stayUp(until: Date, now: Date) -> some View {
        let left = max(0, Int((until.timeIntervalSince(now) / 60).rounded(.up)))
        return VStack(spacing: 16) {
            Image(systemName: "figure.walk").font(.system(size: 54)).foregroundStyle(Theme.green)
            Text("You're up").font(.largeTitle.weight(.bold))
            Text("Stay up: \(left) min left").font(.title2.weight(.semibold)).monospacedDigit()
            Text("Sitting and moving around is fine. Lying still for \(wake.isRehearsing ? WakeGuard.rehearsalStillMinutes : WakeGuard.stillMinutes) minutes, like in bed, brings the alarm back.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).padding(.horizontal, 30)
        }
    }
}

/// Emergency off with the morning lock: locked for the first minutes of a ringing alarm, then a long hold.
/// Before the alarm (e.g. the night before) a short hold skips tomorrow morning.
struct EmergencyOff: View {
    @ObservedObject private var wake = WakeGuard.shared
    var now = Date()

    var body: some View {
        if wake.emergencyLocked, let unlock = wake.emergencyUnlockAt {
            Label("Emergency off unlocks at " + unlock.formatted(date: .omitted, time: .shortened), systemImage: "lock.fill")
                .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 46)
                .background(Theme.card, in: Capsule())
        } else if wake.ringing || wake.watching {
            HoldToTurnOff(seconds: WakeGuard.emergencyHoldSeconds) { wake.turnOffThisMorning() }
        } else {
            HoldToTurnOff(seconds: 5, label: "Hold 5 s to skip the next morning") { wake.turnOffThisMorning() }
        }
    }
}

/// Alarm check: what is really armed right now — read back from the band and from iOS.
struct AlarmCheckView: View {
    @EnvironmentObject var link: BandLink
    @ObservedObject private var wake = WakeGuard.shared
    @State private var phoneAlarms: [String] = []

    var body: some View {
        List {
            Section("Band") {
                Label(link.dataChannel ? "Connected" : "Not connected", systemImage: link.dataChannel ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    .foregroundStyle(link.dataChannel ? Theme.green : Theme.red)
                Label(link.alarmNote.isEmpty ? "No answer from the band yet" : link.alarmNote,
                      systemImage: link.alarmNote.contains("✓") ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(link.alarmNote.contains("✓") ? Theme.green : Theme.yellow)
                if let b = link.battery { Text("Battery \(b)%").foregroundStyle(b >= 25 ? Theme.green : Theme.red) }
            }
            Section("Wake-up system") {
                if let at = wake.waitingFor {
                    Label("Waiting for " + at.formatted(.dateTime.weekday(.abbreviated).hour().minute()), systemImage: "checkmark.circle.fill")
                        .foregroundStyle(Theme.green)
                } else {
                    Label("Not waiting for an alarm", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.yellow)
                }
            }
            Section("iPhone backup alarms held by iOS") {
                if phoneAlarms.isEmpty {
                    Label("None", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.yellow)
                } else {
                    ForEach(phoneAlarms, id: \.self) { Label($0, systemImage: "alarm.fill").foregroundStyle(Theme.green) }
                }
                if !wake.phoneBackupNote.isEmpty { Text(wake.phoneBackupNote).font(.footnote) }
            }
            Section {
                Button("Re-arm everything now") { link.armAlarm(force: true) }
            } footer: {
                Text("Check this before bed. Everything should be green: band armed for your time, the wake-up system waiting for it, and the iPhone backup alarms listed a few minutes after it.")
            }
        }
        .navigationTitle("Alarm check")
        .task {
            while !Task.isCancelled {
                phoneAlarms = await wake.heldPhoneAlarms()
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }
}

/// A plain one-off alarm, separate from the wake-up alarm: the band (which holds one alarm at a time, so the soonest goes on first) and/or an iPhone alarm at the
/// same time. No anti-snooze, no steps. Handy for naps, reminders, and for testing that alarms really fire.
struct ExtraAlarmSection: View {
    @EnvironmentObject var link: BandLink
    @State private var time = Date().addingTimeInterval(180)
    @State private var useBand = true
    @State private var usePhone = true
    @State private var phoneNote = ""

    var body: some View {
        Section {
            DatePicker("Ring at", selection: $time, displayedComponents: .hourAndMinute)
            Toggle("Band vibration", isOn: $useBand)
            Toggle("iPhone alarm (rings even on silent)", isOn: $usePhone)
            HStack {
                Button("In 1 min") { set(Date().addingTimeInterval(65)) }.buttonStyle(.bordered)
                Button("In 5 min") { set(Date().addingTimeInterval(300)) }.buttonStyle(.bordered)
                Spacer()
                Button("Set") { set(nextOccurrence(time)) }.buttonStyle(.borderedProminent)
            }
            if !link.extraAlarmNote.isEmpty && useBand { Text("Band: " + link.extraAlarmNote).font(.footnote) }
            if !phoneNote.isEmpty && usePhone { Text(phoneNote).font(.footnote) }
            Button("Cancel extra alarm", role: .destructive) {
                link.cancelExtraAlarm()
                WakeGuard.shared.cancelExtraPhoneAlarm()
                phoneNote = "iPhone alarm cancelled"
            }
        } header: { Text("Extra alarm (not the wake-up alarm)") } footer: {
            Text("A plain one-time alarm — no steps, no anti-snooze. The band holds one alarm at a time, so the app puts whichever comes first on it and puts your wake-up alarm back right after the extra one rings (keep your phone near the band). An extra alarm within a few minutes of the wake-up alarm rings on the iPhone only.")
        }
    }

    /// The chosen clock time today, or tomorrow if it has passed; at least 70 s ahead (the band needs 60 s).
    private func nextOccurrence(_ t: Date) -> Date {
        let cal = Calendar.current
        let c = cal.dateComponents([.hour, .minute], from: t)
        var d = cal.date(bySettingHour: c.hour ?? 0, minute: c.minute ?? 0, second: 0, of: Date()) ?? t
        if d < Date().addingTimeInterval(70) { d = cal.date(byAdding: .day, value: 1, to: d) ?? d }
        return d
    }

    private func set(_ date: Date) {
        let d = max(date, Date().addingTimeInterval(62))
        time = d
        let cfg = AlarmConfig.current
        if useBand { link.setExtraAlarm(at: d, effects: cfg.effects, seconds: cfg.durationSeconds) }
        if usePhone {
            phoneNote = "Setting the iPhone alarm…"
            WakeGuard.shared.setExtraPhoneAlarm(at: d) { note in DispatchQueue.main.async { phoneNote = note } }
        }
    }
}
