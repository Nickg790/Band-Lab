import SwiftUI

/// Train tab: the 3-week chest push. Today's workout with a weight and rep target for every set (adjusted by how the
/// last set felt), live heart rate from the band per set, a rest timer that buzzes the band, and the day trimmed when
/// recovery is red. Progress (weekly sets per muscle, best lifts, weigh-ins, history) and Food (16:8 window,
/// calories, protein, steps) sit behind the segmented control.
struct TrainView: View {
    @ObservedObject private var coach = TrainCoach.shared
    @EnvironmentObject private var engine: Engine
    @Environment(\.scenePhase) private var phase
    @State private var page: Page = .workout
    @State private var showSettings = false
    @FocusState private var focus: SetField?

    enum Page: String, CaseIterable { case workout = "Workout", progress = "Progress", food = "Food" }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    Picker("Page", selection: $page) {
                        ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    switch page {
                    case .workout: TrainWorkoutPage(focus: $focus)
                    case .progress: TrainProgressPage()
                    case .food: TrainFoodPage()
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
                .animation(.easeInOut(duration: 0.2), value: page)
            }
            .scrollDismissesKeyboard(.interactively)
            .screenBackground()
            .navigationTitle("Train")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: { Image(systemName: "slider.horizontal.3") }
                        .accessibilityLabel("Plan settings")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") {
                        focus = nil
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                    .fontWeight(.semibold)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if coach.started && page == .workout { TrainLiveBar().padding(.horizontal).padding(.bottom, 6) }
            }
            .sheet(isPresented: $showSettings) { TrainSettingsSheet() }
            .sheet(item: $coach.summary) { w in TrainSummaryView(workout: w) }
        }
        .onAppear { coach.ensureDraft() }
        .onChange(of: phase) { _, p in
            coach.scene(active: p == .active)
            if p == .active { coach.ensureDraft() }
        }
    }
}

/// Which set field has the keyboard.
struct SetField: Hashable {
    let id: UUID
    let j: Int
    let reps: Bool
}

// MARK: - Workout page

struct TrainWorkoutPage: View {
    @ObservedObject private var coach = TrainCoach.shared
    @EnvironmentObject private var engine: Engine
    var focus: FocusState<SetField?>.Binding
    @State private var pendingDay: String?
    @State private var confirmRestart = false
    @State private var adding = false

    var body: some View {
        VStack(spacing: 12) {
            if let d = coach.draft {
                TrainHeaderCard(draft: d)
                ReadinessCard()
                if !coach.started, let hint = coach.restHint { hintCard(hint) }
                dayChips(d)
                SectionHeader("Exercises", trailing: coach.started ? "\(coach.doneSets) of \(coach.totalSets) sets" : "tap one to start")
                ForEach(Array(d.ex.enumerated()), id: \.element.id) { i, e in
                    ExerciseCard(e: e, index: i, count: d.ex.count, focus: focus)
                }
                actions
                Text("Targets in blue are what to lift. Type what you really did if it was different, then rate the set: that checks it off, starts the rest timer and sets the next target.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
            } else if let w = coach.finishedToday {
                doneToday(w)
                ReadinessCard()
            } else {
                ProgressView().padding(40)
            }
        }
        .sheet(isPresented: $adding) { ExercisePickerSheet(title: "Add exercise", current: nil) { coach.add(name: $0) } }
        .confirmationDialog("Switch to Day \(pendingDay ?? "")?", isPresented: Binding(get: { pendingDay != nil }, set: { if !$0 { pendingDay = nil } }),
                            titleVisibility: .visible) {
            Button("Switch and clear today's sets", role: .destructive) { if let L = pendingDay { coach.pick(day: L) } }
        } message: { Text("The sets you've checked off in this workout are cleared.") }
        .confirmationDialog("Start this workout over?", isPresented: $confirmRestart, titleVisibility: .visible) {
            Button("Clear all sets", role: .destructive) { coach.discard() }
        }
    }

    private func hintCard(_ s: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "bed.double.fill").foregroundStyle(Theme.sleep)
            Text(s).font(.subheadline)
        }
        .cardStyle(padding: 12)
    }

    private func dayChips(_ d: TDraft) -> some View {
        HStack(spacing: 8) {
            ForEach(TrainPlan.order, id: \.self) { L in
                let on = d.day == L
                Button {
                    guard !on else { return }
                    if coach.doneSets > 0 { pendingDay = L } else { withAnimation(.snappy) { coach.pick(day: L) } }
                } label: {
                    VStack(spacing: 2) {
                        Text(L).font(Theme.number(18, .heavy))
                        Text(TrainPlan.days[L]?.title ?? "").font(.system(size: 9, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                        Circle().fill(L == coach.nextDay ? Theme.accent : .clear).frame(width: 4, height: 4)
                    }
                    .foregroundStyle(on ? .white : Theme.secondaryText)
                    .frame(maxWidth: .infinity).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(on ? Theme.accent.opacity(0.28) : Theme.card))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(on ? Theme.accent.opacity(0.7) : Theme.cardEdge))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Day \(L), \(TrainPlan.days[L]?.title ?? "")\(L == coach.nextDay ? ", next in rotation" : "")")
            }
        }
    }

    private var actions: some View {
        VStack(spacing: 10) {
            Button { coach.finish() } label: {
                Label("Finish workout", systemImage: "flag.checkered").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .disabled(coach.doneSets == 0)
            HStack(spacing: 10) {
                Button { adding = true } label: {
                    Label("Add exercise", systemImage: "plus").frame(maxWidth: .infinity)
                }
                Button { confirmRestart = true } label: {
                    Label("Start over", systemImage: "arrow.counterclockwise").frame(maxWidth: .infinity)
                }
                .disabled(coach.doneSets == 0)
            }
            .buttonStyle(.bordered)
            .tint(Theme.secondaryText)
        }
        .padding(.top, 4)
    }

    private func doneToday(_ w: TWorkout) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                PillLabel("Done today", color: Theme.green)
                Spacer()
                Text("\(coach.weekDone) of 4 this week").font(.caption).foregroundStyle(.secondary)
            }
            Text(w.title).font(Theme.number(22, .heavy))
            DetailStatRow(stats: [
                DetailStat(label: "Sets", value: "\(w.sets)"),
                DetailStat(label: "Minutes", value: "\(Int(w.minutes.rounded()))"),
                DetailStat(label: "Strain", value: w.strain.map { String(format: "%.1f", $0) } ?? "–", color: Theme.strain),
                DetailStat(label: "kcal", value: w.calories.map { "\(Int($0.rounded()))" } ?? "–"),
            ])
            if let prs = w.prs, !prs.isEmpty {
                Label(prs.count == 1 ? "New best: \(prs[0])" : "\(prs.count) new bests", systemImage: "trophy.fill")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.yellow)
            }
            HStack(spacing: 10) {
                Button { coach.summary = w } label: { Text("See summary").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered)
                Button { coach.startAnother() } label: { Text("Next: Day \(coach.nextDay)").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered).tint(Theme.secondaryText)
            }
            Text("Recover tonight: 7.5 h+ of sleep is when the chest actually grows.").font(.footnote).foregroundStyle(.secondary)
        }
        .cardStyle()
    }
}

// MARK: - Header

struct TrainHeaderCard: View {
    @ObservedObject private var coach = TrainCoach.shared
    @ObservedObject private var clock = TrainClock.shared
    let draft: TDraft

    var body: some View {
        let b = coach.block
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                PillLabel(blockText(b), color: Theme.accent)
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    ForEach(0..<4, id: \.self) { i in
                        Circle().fill(i < coach.weekDone ? Theme.green : Theme.track).frame(width: 8, height: 8)
                    }
                }
                .accessibilityLabel("\(coach.weekDone) of 4 workouts this week")
                Text("\(min(coach.weekDone + (coach.started ? 1 : 0), 4))/4").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Text(draft.title).font(Theme.number(24, .heavy)).lineLimit(1).minimumScaleFactor(0.7)
            if !draft.why.isEmpty {
                Text(draft.why).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if coach.started {
                ProgressView(value: Double(coach.doneSets), total: Double(max(1, coach.totalSets))).tint(Theme.accent)
                HStack {
                    Text("\(coach.doneSets) of \(coach.totalSets) sets").font(.caption.monospacedDigit())
                    Spacer()
                    if let s = draft.startedAt {
                        Label(elapsed(clock.now.timeIntervalSince(s)), systemImage: "timer").font(.caption.monospacedDigit())
                            .foregroundStyle(clock.now.timeIntervalSince(s) > 45 * 60 ? Theme.yellow : Theme.secondaryText)
                    }
                }
                .foregroundStyle(Theme.secondaryText)
            }
        }
        .cardStyle()
    }

    private func blockText(_ b: (week: Int, day: Int)) -> String {
        if b.week == 0 { return "Block starts \(TrainMath.date(coach.prefs.blockStart).formatted(.dateTime.month().day()))" }
        if b.week <= 3 { return "Week \(b.week) of 3 · day \(b.day)" }
        return "Block done · keep going"
    }

    private func elapsed(_ t: TimeInterval) -> String {
        let s = max(0, Int(t)); return String(format: "%d:%02d", s / 60, s % 60)
    }
}

// MARK: - Readiness

struct ReadinessCard: View {
    @ObservedObject private var coach = TrainCoach.shared
    @EnvironmentObject private var engine: Engine

    var body: some View {
        let r = coach.readiness
        let color = r.level == .green ? Theme.green : r.level == .yellow ? Theme.yellow : r.level == .red ? Theme.red : Theme.secondaryText
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                ZStack {
                    Circle().stroke(Theme.track, lineWidth: 6)
                    Circle().trim(from: 0, to: CGFloat((r.recovery ?? 0) / 100))
                        .stroke(color, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .shadow(color: color.opacity(0.5), radius: 4)
                    Text(r.recovery.map { "\(Int($0.rounded()))" } ?? "–").font(Theme.number(17, .heavy)).monospacedDigit()
                }
                .frame(width: 50, height: 50)
                .accessibilityLabel("Recovery \(r.recovery.map { "\(Int($0)) percent" } ?? "unknown")")
                VStack(alignment: .leading, spacing: 3) {
                    Text(r.headline).font(.subheadline.weight(.bold)).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
                    Text(r.advice).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let n = coach.lastNight {
                let u = coach.usual
                HStack(spacing: 6) {
                    chip("Sleep", String(format: "%.1f h", n.asleepMin / 60), good: n.asleepMin >= 420)
                    if let v = n.rhr { chip("RHR", "\(Int(v.rounded()))", good: u.rhr.map { v <= $0 + 2 }) }
                    if let v = n.hrv { chip("HRV", "\(Int(v.rounded())) ms", good: u.hrv.map { v >= $0 * 0.9 }) }
                }
            }
            if let d = coach.draft, !coach.started, r.level == .red || d.lighter {
                Toggle(isOn: Binding(get: { d.lighter }, set: { coach.setLighter($0) })) {
                    Text("Lighter day: one set fewer").font(.subheadline)
                }
                .tint(Theme.accent)
            }
        }
        .cardStyle(tint: r.level == .red ? Theme.red : nil)
    }

    private func chip(_ label: String, _ value: String, good: Bool?) -> some View {
        HStack(spacing: 4) {
            Text(label.uppercased()).font(.system(size: 9, weight: .heavy)).foregroundStyle(Theme.secondaryText)
            Text(value).font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(good == nil ? Color.primary : good! ? Theme.green : Theme.yellow)
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Theme.cardHigh, in: Capsule())
    }
}

// MARK: - Live bar (heart rate + rest timer, pinned above the tab bar during a workout)

struct TrainLiveBar: View {
    @ObservedObject private var coach = TrainCoach.shared
    @ObservedObject private var clock = TrainClock.shared
    @ObservedObject private var link = BandLink.shared

    var body: some View {
        let hr = link.liveHR
        let zone = HeartZones.zone(hr.map(Double.init))
        HStack(spacing: 12) {
            VStack(spacing: 0) {
                HStack(spacing: 3) {
                    Image(systemName: "heart.fill").font(.caption).foregroundStyle(hr == nil ? .gray : Theme.red)
                        .symbolEffect(.pulse, isActive: hr != nil)
                    Text(hr.map(String.init) ?? "–").font(Theme.number(26, .heavy)).monospacedDigit()
                        .contentTransition(.numericText()).animation(.snappy, value: hr)
                }
                Text(hr == nil ? "no band" : zone == 0 ? "resting" : "zone \(zone)")
                    .font(.system(size: 10, weight: .bold)).foregroundStyle(hr == nil ? .gray : HeartZones.color(zone))
            }
            .frame(minWidth: 62)
            Rectangle().fill(Theme.line).frame(width: 1, height: 36)
            if let left = coach.restLeft {
                rest(left, hr: hr)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text("NEXT").font(.system(size: 9, weight: .heavy)).tracking(1).foregroundStyle(Theme.secondaryText)
                    Text(coach.nextSetText ?? "All sets done: tap Finish").font(.subheadline.weight(.semibold))
                        .lineLimit(2).minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background {
            RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous).fill(Theme.cardHigh)
                .shadow(color: .black.opacity(0.6), radius: 12, y: 4)
        }
        .overlay(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous).strokeBorder(Theme.cardEdge))
    }

    private func rest(_ left: Int, hr: Int?) -> some View {
        let frac = coach.restLength > 0 ? Double(left) / Double(coach.restLength) : 0
        let recovered = hr.map { $0 <= coach.recoveredHR } ?? false
        return HStack(spacing: 10) {
            ZStack {
                Circle().stroke(Theme.track, lineWidth: 4)
                Circle().trim(from: 0, to: CGFloat(frac)).stroke(Theme.accent, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90)).animation(.linear(duration: 1), value: left)
                Text(String(format: "%d:%02d", left / 60, left % 60)).font(.system(size: 12, weight: .heavy, design: .rounded)).monospacedDigit()
            }
            .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 1) {
                Text("REST").font(.system(size: 9, weight: .heavy)).tracking(1).foregroundStyle(Theme.secondaryText)
                if let p = coach.restPeak, let h = hr, p > h {
                    Text("\(p) → \(h)  ↓\(p - h)").font(.caption.weight(.semibold).monospacedDigit())
                }
                Text(recovered ? "Heart rate is back down" : "Ready below \(coach.recoveredHR) bpm")
                    .font(.caption2).foregroundStyle(recovered ? Theme.green : Theme.secondaryText)
            }
            Spacer(minLength: 0)
            Button("+30") { coach.addRest(30) }.font(.caption.weight(.bold)).buttonStyle(.bordered).tint(Theme.secondaryText)
            Button { coach.skipRest() } label: { Image(systemName: "forward.end.fill") }
                .font(.caption).buttonStyle(.bordered).tint(Theme.secondaryText).accessibilityLabel("Skip rest")
        }
    }
}
